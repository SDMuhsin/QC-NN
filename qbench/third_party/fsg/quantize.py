# Vendored verbatim from https://github.com/two-tiger/FSG (utils/quantize.py)
# commit 9559b30eb8f6fdedc2a67f905e4d202360dd77c5. The repository has no LICENSE file at this commit (all rights reserved
# by default; the code builds on csyhhu/MetaQuant, see the repository README).
# The classes below are copied unchanged from utils/quantize.py; only the imports are new.
# Do not edit: adapted only through qbench/methods/binary/fsg.py.
import torch


class Function_BWN(torch.autograd.Function):

    @staticmethod
    def forward(ctx, weight):
        ctx.save_for_backward(weight)
        return torch.sign(weight)

    @staticmethod
    def backward(ctx, grad_outputs):
        weight, = ctx.saved_tensors
        gate = (torch.abs(weight) <= 1).float()
        grad_inputs = grad_outputs * gate
        return grad_inputs, None


class Function_STE(torch.autograd.Function):

    @staticmethod
    def forward(ctx, weight, bitW):
        ctx.save_for_backward(weight)
        n = float(2 ** bitW - 1)
        return torch.round(weight * n) / n

    @staticmethod
    def backward(ctx, grad_outputs):
        weight, = ctx.saved_tensors
        gate = (torch.abs(weight) <= 1).float()
        grad_inputs = grad_outputs * gate
        return grad_inputs, None
