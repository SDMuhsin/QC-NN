"""Shared helpers of the measurement tools: input dither below the int8 input rounding of the integer golden."""
import torch

from qc18b import data


def dither(x, eps, gen):
    """uint8 NHWC -> float NHWC with uniform noise of amplitude +-eps (pixel units); eps = 0: the image itself."""
    x = x.float()
    return x + eps * (2 * torch.rand(x.shape, generator=gen, device=x.device) - 1) if eps else x


def prep_float(x):
    """float NHWC pixel values -> normalised NCHW channels_last (qc18b.data.prep for non-integer pixels)."""
    m = torch.tensor(data.MEAN, device=x.device)
    s = torch.tensor(data.STD, device=x.device)
    return ((x / 255 - m) / s).permute(0, 3, 1, 2).contiguous(memory_format=torch.channels_last)
