import numpy as np
import torch

from srbench.imresize import bicubic_lr, imresize
from srbench.metrics import psnr, ssim, y_metrics
from srbench.model import PlainUSR


def test_forward_shape_and_param_count():
    m = PlainUSR()
    assert m(torch.rand(2, 3, 20, 28)).shape == (2, 3, 80, 112)
    assert sum(p.numel() for p in m.parameters()) == 165_492      # the released PlainUSRM_Rep_x4.pth


def test_identity_path_starts_as_nearest_upsampling():
    m = PlainUSR()
    for p in m.parameters():
        p.data.zero_()
    m.init_weights()
    x = torch.rand(1, 3, 8, 8)
    assert torch.allclose(m(x), x.repeat_interleave(4, 2).repeat_interleave(4, 3), atol=1e-6)


def test_psnr_ssim_known_values():
    a = np.random.default_rng(0).integers(0, 256, (40, 40, 3), dtype=np.uint8)
    p, s = y_metrics(a, a)
    assert p == float("inf") and abs(s - 1.0) < 1e-9
    y = np.full((20, 20), 100.0)
    assert abs(psnr(y, y + 1.0) - 10 * np.log10(255 ** 2)) < 1e-9          # MSE 1 -> 48.1308 dB
    assert abs(psnr(y, y + 5.0) - 10 * np.log10(255 ** 2 / 25)) < 1e-9
    assert abs(ssim(y, y) - 1.0) < 1e-9
    white, black = np.full((20, 20), 255.0), np.zeros((20, 20))
    assert ssim(white, black) < 1e-3


def test_rgb_to_y_of_white_and_black():
    from srbench.metrics import rgb_to_y
    assert rgb_to_y(np.full((2, 2, 3), 255, np.uint8)).max() == 235 and rgb_to_y(np.zeros((2, 2, 3), np.uint8)).max() == 16


def test_imresize_constant_and_size():
    img = np.full((32, 48, 3), 77.0)
    down = imresize(img, 0.25)
    assert down.shape == (8, 12, 3) and np.allclose(down, 77.0)
    assert imresize(down, 4).shape == (32, 48, 3) and np.allclose(imresize(down, 4), 77.0)
    assert bicubic_lr(np.full((16, 16, 3), 9, np.uint8), 4).shape == (4, 4, 3)
