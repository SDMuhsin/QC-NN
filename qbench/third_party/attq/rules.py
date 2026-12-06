# Vendored verbatim from https://github.com/yamilvindas/aTTQ
# commit 36e3f4fe3e522c72814a7c51d650d574132288dd, CeCILL-B licence (see LICENSE in this directory).
# The methods below are copied unchanged from ``class Experiment`` of src/Experiments/experiment_aTTQ.py
# (quantize, get_grads) and src/Experiments/experiment_TTQ.py (initial_scales, inherited by aTTQ).  Only the class
# shell is new: it carries no __init__, the caller sets self.t_min / self.t_max / self.device as the source's
# __init__ does.
# Do not edit: adapted only through qbench/methods/ternary/.
import torch


class ATTQRules:
    """Quantizer, gradients and initial scales of aTTQ."""

    def quantize(self, kernel, w_p, w_n):
        """
        Function based on: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py
        ATTENTION: it is not the same function as we change the method to quantize
        the weights.

        Return quantized weights of a layer.
        Only possible values of quantized weights are: {zero, w_p, -w_n}.
        """
        # Our proposed approach
        delta_min = kernel.mean() + self.t_min*kernel.std()
        delta_max = kernel.mean() + self.t_max*kernel.std()
        a = (kernel > delta_max).float()
        b = (kernel < delta_min).float()
        return w_p*a + w_n*b

    def get_grads(self, kernel_grad, kernel, w_p, w_n):
        """
        Function from: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py
        ATTENTION: it is not the same function as we change the method to quantize
        the weights.

        Arguments:
            kernel_grad: gradient with respect to quantized kernel.
            kernel: corresponding full precision kernel.
            w_p, w_n: scaling factors.
        Returns:
            1. gradient for the full precision kernel.
            2. gradient for w_p.
            3. gradient for w_n.
        """
        # Our proposed approach
        delta_min = kernel.mean() + self.t_min*kernel.std()
        delta_max = kernel.mean() + self.t_max*kernel.std()
        # masks
        a = (kernel > delta_max).float()
        b = (kernel < delta_min).float()
        c = torch.ones(kernel.size()).to(self.device) - a - b
        # scaled kernel grad and grads for scaling factors (w_p, w_n)
        return w_p*a*kernel_grad + w_n*b*kernel_grad + 1.0*c*kernel_grad,\
            (a*kernel_grad).sum(), (b*kernel_grad).sum()

    def initial_scales(self, kernel):
        return 1.0, 1.0
