"""PlainUSR-M x4 in its plain (fused, inference-form) architecture.

Port of ``PlainUSR_general_inference`` of PlainUSR (Wang et al., "PlainUSR: Chasing Faster ConvNet for Efficient
Super-Resolution", ACCV 2024, arXiv 2409.13435), official code https://github.com/icandle/PlainUSR (MIT license,
Copyright (c) 2023 NTIRE 2023 Challenge on Efficient SR Organizers), file
``2024_PlainUSR_ACCV/archs/PlainUSR_inference_arch.py``, with the "M" configuration of its released
``PlainUSRM_Rep_x4.pth`` (165,492 parameters): ``n_feat 48, im_feat [48, 32, 16], attn_feat 8``.

The network is the folded form (plain 3x3 / 1x1 convs with bias, LeakyReLU, local-importance attention with
soft-pooling) and is trained directly in this form.  The only code change is that the official ``fast_forward`` writes
each block's output back into the feature tensor in place (inference only); here it is the equivalent
``cat([block(x[:, :c]), x[:, c:]])``, which autograd can differentiate.  The head conv and the tail conv are the
network's first and last conv; both carry the identity path of the input image (``init_weights``).
"""
from __future__ import annotations

import torch
import torch.nn.functional as F
from torch import nn

N_FEAT = 48
IM_FEAT = (48, 32, 16)
ATTN_FEAT = 8
SCALE = 4
BLOCKS = ("block1", "block2", "blockm", "block3", "block4")     # PlainUSR's blocks in forward order


class SoftPooling2D(nn.Module):
    def __init__(self, kernel_size: int, stride: int | None = None, padding: int = 0) -> None:
        super().__init__()
        self.avgpool = nn.AvgPool2d(kernel_size, stride, padding, count_include_pad=False)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x_exp = torch.exp(x)
        return self.avgpool(x_exp * x) / self.avgpool(x_exp)


class LocalAttention(nn.Module):
    """Attention on local importance (the paper's LIA): pooled low-resolution heat map times a 1-channel gate."""

    def __init__(self, channels: int, f: int) -> None:
        super().__init__()
        self.body = nn.Sequential(
            nn.Conv2d(channels, f, 1),
            SoftPooling2D(7, stride=3),
            nn.Conv2d(f, f, kernel_size=3, stride=2, padding=1),
            nn.Conv2d(f, channels, 3, padding=1),
            nn.Sigmoid())

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        g = torch.sigmoid(x[:, :1])
        w = F.interpolate(self.body(x), (x.size(2), x.size(3)), mode="bilinear", align_corners=False)
        return x * w * g


class Block(nn.Module):
    """conv3x3, LeakyReLU(0.05), conv3x3, local attention."""

    def __init__(self, n_feat: int, f: int) -> None:
        super().__init__()
        self.body = nn.Sequential(nn.Conv2d(n_feat, n_feat, 3, 1, 1), nn.LeakyReLU(0.05, True),
                                  nn.Conv2d(n_feat, n_feat, 3, 1, 1), LocalAttention(n_feat, f))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.body(x)


class PlainUSR(nn.Module):
    """``PlainUSR_general_inference``; the defaults are PlainUSR-M x4."""

    def __init__(self, n_feat: int = N_FEAT, im_feat: tuple[int, int, int] = IM_FEAT, attn_feat: int = ATTN_FEAT,
                 scale: int = SCALE) -> None:
        super().__init__()
        self.n_feat, self.scale, self.im_feat = n_feat, scale, tuple(im_feat)
        self.head = nn.Conv2d(3, n_feat + 3, 3, 1, 1)
        self.block1 = Block(im_feat[0], attn_feat)
        self.block2 = Block(im_feat[1], attn_feat)
        self.blockm = Block(im_feat[2], attn_feat)
        self.block3 = Block(im_feat[1], attn_feat)
        self.block4 = Block(im_feat[0], attn_feat)
        self.tail = nn.Sequential(nn.Conv2d(n_feat + 3, 3 * scale ** 2, 3, 1, 1), nn.PixelShuffle(scale))
        self.init_weights()

    @torch.no_grad()
    def init_weights(self) -> None:
        s2 = self.scale ** 2
        for i in range(3):                                   # image passes through the head and tail unchanged
            self.head.weight[-3 + i, i, 1, 1] += 1
            self.tail[0].weight[i * s2:(i + 1) * s2, -3 + i, 1, 1] += 1

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = self.head(x)
        for block, c in ((self.block1, self.im_feat[0]), (self.block2, self.im_feat[1]),
                         (self.blockm, self.im_feat[2]), (self.block3, self.im_feat[1]),
                         (self.block4, self.im_feat[0])):
            x = torch.cat([block(x[:, :c]), x[:, c:]], 1)
        return self.tail(x)
