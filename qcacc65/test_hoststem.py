"""CUDA_VISIBLE_DEVICES= python3 -m qcacc65.test_hoststem"""
import torch
import torch.nn.functional as F

from qc18.model import QCResNet18

from .hoststem import HostStem, attach, expand


def model():
    torch.manual_seed(0)
    return QCResNet18("signed", 8, num_classes=100)


def test_expand():
    x = torch.randn(2, 3, 5, 6)
    for kind in ("gain", "dup"):
        e = expand(x, kind)
        assert e.shape == (2, 8, 5, 6) and e.dtype == x.dtype
        assert e.is_contiguous(memory_format=torch.channels_last)
    r, g, b = x[:, 0], x[:, 1], x[:, 2]
    y = (r + g + b) / 3
    e = expand(x, "gain")
    for i, ref in enumerate([r, g, b, r / 2, g / 2, b / 2, y, y / 2]):
        assert torch.allclose(e[:, i], ref, atol=1e-6)
    e = expand(x, "dup")
    for i, ref in enumerate([r, g, b, r, g, b, r, g]):
        assert torch.equal(e[:, i], ref)
    print("PASS expand")


def test_attach():
    for kind in ("gain", "dup"):
        m = model()
        keys = {k: v.shape for k, v in m.state_dict().items()}
        plain = m.stem.conv.get_weight()
        assert plain.shape == (64, 3, 3, 3)
        attach(m, kind)
        assert isinstance(m.stem, HostStem) and m.stem.conv.cin == 8
        assert {k: v.shape for k, v in m.state_dict().items()} == keys
        assert m.stem.conv.theta.shape == (8, 9, 8)
        w = m.stem.conv.get_weight()
        assert w.shape == (64, 8, 3, 3)
        assert torch.equal(w[:, :3], plain)                    # same theta: first 3 channels unchanged
        x = torch.randn(2, 3, 8, 8)
        m.eval()
        ref = m.stem.bn(F.conv2d(expand(x, kind), w, padding=1))
        assert torch.allclose(m.stem(x), ref, atol=1e-5)
        if kind == "dup":                                      # dup == plain 3-channel conv with folded weights
            fold = torch.stack([w[:, 0] + w[:, 3] + w[:, 6], w[:, 1] + w[:, 4] + w[:, 7], w[:, 2] + w[:, 5]], 1)
            assert torch.allclose(m.stem.conv(expand(x, kind)), F.conv2d(x, fold, padding=1), atol=1e-4)
        print(f"PASS attach {kind}")


if __name__ == "__main__":
    test_expand()
    test_attach()
