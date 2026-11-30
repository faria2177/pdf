"""Train DocNet: a small U-Net that outputs the document mask.

    python3 tool/docnet/train.py data1.npz [data2.npz ...] --out docnet.pt

Input 1×3×160×160 RGB in [0, 1] (photo squashed to a square), output
1×1×80×80 logits. ~0.2 M parameters; runs in a few milliseconds on a
phone with ncnn. Only ncnn-friendly layers: Conv, ReLU, nearest upsample,
concat.
"""
import argparse
import os
import time

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F


def conv(cin, cout, stride=1):
    return nn.Sequential(
        nn.Conv2d(cin, cout, 3, stride, 1, bias=False),
        nn.BatchNorm2d(cout),
        nn.ReLU(inplace=True))


def dw(cin, cout, dilation=1):
    """Depthwise-separable 3×3 (optionally dilated for a wider view)."""
    return nn.Sequential(
        nn.Conv2d(cin, cin, 3, 1, dilation, dilation=dilation, groups=cin, bias=False),
        nn.BatchNorm2d(cin),
        nn.ReLU(inplace=True),
        nn.Conv2d(cin, cout, 1, bias=False),
        nn.BatchNorm2d(cout),
        nn.ReLU(inplace=True))


class DocNet(nn.Module):
    """v2: wider U-Net, a dilated context block at 10×10 (sees the whole page
    shape, e.g. a fold across two pages), bilinear upsampling for smoother
    edges. Uses only Convolution / ConvolutionDepthWise / Interp / Concat in
    ncnn (the layers libds_docnet.so is built with)."""

    def __init__(self):
        super().__init__()
        self.e1 = nn.Sequential(conv(3, 24, 2), conv(24, 24))                # 80
        self.e2 = nn.Sequential(conv(24, 48, 2), dw(48, 48))                 # 40
        self.e3 = nn.Sequential(conv(48, 96, 2), dw(96, 96), dw(96, 96))     # 20
        self.e4 = nn.Sequential(conv(96, 144, 2), dw(144, 144),
                                dw(144, 144, 2), dw(144, 144, 4), dw(144, 144))  # 10
        self.d3 = nn.Sequential(dw(144 + 96, 96), dw(96, 96))
        self.d2 = dw(96 + 48, 48)
        self.d1 = nn.Sequential(dw(48 + 24, 24), dw(24, 24))
        self.head = nn.Conv2d(24, 1, 1)

    @staticmethod
    def up(x):
        return F.interpolate(x, scale_factor=2.0, mode='bilinear', align_corners=False)

    def forward(self, x):
        e1 = self.e1(x)
        e2 = self.e2(e1)
        e3 = self.e3(e2)
        e4 = self.e4(e3)
        d3 = self.d3(torch.cat([self.up(e4), e3], 1))
        d2 = self.d2(torch.cat([self.up(d3), e2], 1))
        d1 = self.d1(torch.cat([self.up(d2), e1], 1))
        return self.head(d1)


def augment(x, y):
    if torch.rand(1) < .5:
        x, y = x.flip(3), y.flip(3)
    if torch.rand(1) < .3:
        x, y = x.flip(2), y.flip(2)
    if torch.rand(1) < .3:
        x, y = x.transpose(2, 3), y.transpose(2, 3)
    # brightness / contrast jitter per sample
    b = x.shape[0]
    gain = torch.empty(b, 1, 1, 1).uniform_(.7, 1.25)
    bias = torch.empty(b, 1, 1, 1).uniform_(-.08, .08)
    x = (x * gain + bias).clamp(0, 1)
    # colour: random channel order, some samples greyscale
    if torch.rand(1) < .5:
        x = x[:, torch.randperm(3)]
    grey = torch.rand(b, 1, 1, 1) < .2
    x = torch.where(grey, x.mean(1, keepdim=True).expand_as(x), x)
    x = (x + torch.randn_like(x) * .02).clamp(0, 1)
    return x, y


def loss_fn(logits, y):
    # Pixels near the page outline count 4× — the corners come from there.
    edge = (F.max_pool2d(y, 5, 1, 2) - (-F.max_pool2d(-y, 5, 1, 2))).clamp(0, 1)
    bce = F.binary_cross_entropy_with_logits(logits, y, weight=1 + 3 * edge)
    p = torch.sigmoid(logits)
    inter = (p * y).sum((1, 2, 3))
    dice = 1 - (2 * inter + 1) / (p.sum((1, 2, 3)) + y.sum((1, 2, 3)) + 1)
    return bce + dice.mean()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('data', nargs='+')
    ap.add_argument('--out', default='docnet.pt')
    ap.add_argument('--epochs', type=int, default=24)
    ap.add_argument('--batch', type=int, default=64)
    ap.add_argument('--init', help='start from these weights (fine-tuning)')
    ap.add_argument('--lr', type=float, default=3e-3)
    args = ap.parse_args()
    torch.set_num_threads(max(2, min(4, os.cpu_count() or 2)))
    torch.manual_seed(0)
    xs, ys = [], []
    for path in args.data:
        d = np.load(path)
        xs.append(d['x'])
        ys.append(d['y'])
    x = torch.from_numpy(np.concatenate(xs)).permute(0, 3, 1, 2).contiguous()
    y = torch.from_numpy(np.concatenate(ys)).unsqueeze(1).contiguous()
    n_val = 300
    xv, yv = x[:n_val], y[:n_val]
    xt, yt = x[n_val:], y[n_val:]
    model = DocNet()
    if args.init:
        model.load_state_dict(torch.load(args.init, map_location='cpu'))
    print('params', sum(p.numel() for p in model.parameters()))
    opt = torch.optim.AdamW(model.parameters(), args.lr, weight_decay=1e-4)
    steps = args.epochs * (len(xt) // args.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, args.lr, total_steps=steps)
    for epoch in range(args.epochs):
        model.train()
        perm = torch.randperm(len(xt))
        t0 = time.time()
        total = 0.0
        for i in range(len(xt) // args.batch):
            idx = perm[i * args.batch:(i + 1) * args.batch]
            bx = xt[idx].float() / 255
            by = yt[idx].float()
            bx, by = augment(bx, by)
            loss = loss_fn(model(bx), by)
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
            total += loss.item()
        model.eval()
        with torch.no_grad():
            pv = torch.cat([model(xv[i:i + 100].float() / 255) for i in range(0, n_val, 100)]) > 0
            inter = (pv & (yv > 0)).sum((1, 2, 3)).float()
            union = (pv | (yv > 0)).sum((1, 2, 3)).float()
            miou = (inter / union.clamp(min=1)).mean().item()
        print(f'epoch {epoch + 1} loss {total / (len(xt) // args.batch):.4f} '
              f'val mIoU {miou:.4f} {time.time() - t0:.0f}s', flush=True)
        torch.save(model.state_dict(), args.out)
        torch.save(model.state_dict(), f'{args.out}.e{epoch + 1}')


if __name__ == '__main__':
    main()
