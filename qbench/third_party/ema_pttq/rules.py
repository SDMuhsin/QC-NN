# Vendored verbatim from https://github.com/SDMuhsin/Trainable-Pruned-Ternary-Quantization-with-Exponential-Moving-Average-Thresholds
# commit 16031877569727a45397ad86442672ce01ba1ac8, CeCILL-B licence (see LICENSE in this directory).
# The methods below are copied unchanged from ``class Experiment`` of src/Experiments/experiment_TTQ.py,
# experiment_pTTQ.py and experiment_pTTQ_experimental.py (one class per file).  Only the class shells are new: a shell
# carries no __init__, the caller sets the attributes the methods read (self.t / self.k / self.a / self.b /
# self.alpha / self.beta / self.device / self.pruning_function / self.pruning_function_type / self.init_x /
# self.init_y / self.parameters_exp / self._current_layer_id), exactly as the source's __init__ and optimize_step do.
# Do not edit: adapted only through qbench/methods/ternary/.
import torch


class TTQRules:
    """Quantizer, gradients and initial scales of TTQ (experiment_TTQ.py)."""

    def quantize(self, kernel, w_p, w_n):
        """
        Function from: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py

        Return quantized weights of a layer.
        Only possible values of quantized weights are: {zero, w_p, -w_n}.
        """
        delta = self.t*kernel.abs().max()
        a = (kernel > delta).float()
        b = (kernel < -delta).float()
        return w_p*a + (-w_n*b)

    def get_grads(self, kernel_grad, kernel, w_p, w_n):
        """
        Function from: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py

        Arguments:
            kernel_grad: gradient with respect to quantized kernel.
            kernel: corresponding full precision kernel.
            w_p, w_n: scaling factors.
            t: hyperparameter for quantization.
        Returns:
            1. gradient for the full precision kernel.
            2. gradient for w_p.
            3. gradient for w_n.
        """
        delta = self.t*kernel.abs().max()
        # masks
        a = (kernel > delta).float()
        b = (kernel < -delta).float()
        c = torch.ones(kernel.size()).to(self.device) - a - b
        # scaled kernel grad and grads for scaling factors (w_p, w_n)
        return w_p*a*kernel_grad + w_n*b*kernel_grad + 1.0*c*kernel_grad,\
            (a*kernel_grad).sum(), (b*kernel_grad).sum()

    def initial_scales(self, kernel):
        return 1.0, 1.0


class PTTQRules:
    """Quantizer, gradients, initial scales / thresholds of pTTQ (experiment_pTTQ.py)."""

    def quantize(self, kernel, w_p, w_n):
        """
        Function from inspired from https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py
        ATTENTION: it is not the same function as we change the method to quantize
        the weights.

        Return quantized weights of a layer.
        Only possible values of quantized weights are: {zero, w_p, -w_n}.

        When k != 1.0, the pruning thresholds are scaled by k (same as EMA-pTTQ).
        """
        # Getting the pruned kernel (k scales the threshold params)
        pruned_kernel = self.pruning_function(kernel, self.alpha, self.k * self.a, self.k * self.b)
        A = (pruned_kernel > 0).float()
        B = (pruned_kernel < 0).float()
        return w_p*A + (-w_n*B)

    def get_grads(self, kernel_grad, kernel, w_p, w_n):
        """
        Function from: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py

        Arguments:
            kernel_grad: gradient with respect to quantized kernel.
            kernel: corresponding full precision kernel.
            w_p, w_n: scaling factors.
            t: hyperparameter for quantization.
        Returns:
            1. gradient for the full precision kernel.
            2. gradient for w_p.
            3. gradient for w_n.
            4. gradient for a
            5. gradient for b
            6. gradient for alpha
        """
        # Grads of w_p and w_n (use k-scaled thresholds for pruning mask)
        pruned_kernel = self.pruning_function(kernel, self.alpha, self.k * self.a, self.k * self.b)
        A = (pruned_kernel > 0).float()
        B = (pruned_kernel < 0).float()
        c = torch.ones(pruned_kernel.size()).to(self.device) - A - B
        grad_fp_kernel = w_p*A*kernel_grad + w_n*B*kernel_grad + 1.0*c*kernel_grad
        grad_wp = (A*kernel_grad).sum()
        grad_wn = (B*kernel_grad).sum()

        # Grads
        # NOTE: All threshold/alpha gradients are modulated by kernel_grad (loss gradient)
        # via straight-through estimation. Without this, dP/da is always >= 0, causing
        # thresholds to monotonically decrease and sparsity to collapse.
        # When k != 1.0, deltas are k-scaled and grad_a/grad_b get an extra k factor
        # from the chain rule: d(k*a)/d(a) = k.
        if (self.pruning_function_type == 'manessi_asymmetric_pTTQ'):
            # Grads of the thresholds hyperparameters (k-scaled deltas)
            kernel_mean, kernel_std = kernel.mean(), kernel.std()
            delta_min = self.k * (kernel_mean + self.a*kernel_std).abs()
            delta_max = self.k * (kernel_mean + self.b*kernel_std).abs()
            grad_a = (kernel_grad * (
                            kernel_std*torch.heaviside((-kernel-delta_min).float(),  torch.tensor([0]).float().to(self.device) )\
                            - kernel_std*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))\
                            + kernel_std*delta_min*self.alpha*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min)))
                     )).sum()
            grad_b = (kernel_grad * (
                            -kernel_std*torch.heaviside((kernel-delta_max).float(),  torch.tensor([0]).float().to(self.device) )\
                            + kernel_std*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))\
                            - kernel_std*delta_max*self.alpha*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max)))
                     )).sum()
            # Grads of alpha
            grad_alpha = (kernel_grad * (
                        delta_max*(kernel-delta_max)*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max)))\
                        + delta_min*(kernel+delta_min)*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min)))
                        )).sum()

        elif (self.pruning_function_type == 'manessi_asymmetric'):
            # Grads of a and b (loss-modulated via kernel_grad, k-scaled thresholds)
            a_eff = self.k * self.a
            b_eff = self.k * self.b
            grad_a = (kernel_grad * (
                        torch.heaviside((-kernel-a_eff).float(),  torch.tensor([0]).float().to(self.device) )\
                        - torch.nn.functional.sigmoid(self.alpha*(-kernel-a_eff))\
                        + a_eff*self.alpha*torch.nn.functional.sigmoid(self.alpha*(-kernel-a_eff))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-a_eff)))
                     )).sum()
            grad_b = (kernel_grad * (
                        -torch.heaviside((kernel-b_eff).float(),  torch.tensor([0]).float().to(self.device) )\
                        + torch.nn.functional.sigmoid(self.alpha*(kernel-b_eff))\
                        - b_eff*self.alpha*torch.nn.functional.sigmoid(self.alpha*(kernel-b_eff))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-b_eff)))
                     )).sum()
            # Grads of alpha (uses k-scaled thresholds)
            grad_alpha = (kernel_grad * (
                        b_eff*(kernel-b_eff)*torch.nn.functional.sigmoid(self.alpha*(kernel-b_eff))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-b_eff)))\
                        + a_eff*(kernel+a_eff)*torch.nn.functional.sigmoid(self.alpha*(-kernel-a_eff))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-a_eff)))
                        )).sum()


        else:
            raise ValueError("Pruning function {} is not valid".format(self.pruning_function_type))

        # Chain rule: d(loss)/d(a) = d(loss)/d(k*a) * k
        grad_a = self.k * grad_a
        grad_b = self.k * grad_b

        return grad_fp_kernel, grad_wp, grad_wn, grad_a, grad_b, grad_alpha

    def initial_scales(self, kernel):
        """Override TTQ's default (1.0, 1.0) to support smart_initial_scales.

        Required for architectures without BatchNorm after quantized layers
        (e.g. ConvNeXt with LayerNorm) where the default 1.0 scaling causes
        a catastrophic scale mismatch.
        """
        if not self.parameters_exp.get('smart_initial_scales', False):
            return 1.0, 1.0

        k_mean, k_std = kernel.mean(), kernel.std()
        delta = abs(k_mean + self.init_x * k_std)

        pos_mask = kernel > delta
        neg_mask = kernel < -delta

        w_p = kernel[pos_mask].mean().item() if pos_mask.any() else 1.0
        w_n = (-kernel[neg_mask]).mean().item() if neg_mask.any() else 1.0
        return w_p, w_n

    def initial_thresholds(self, kernel):
        return self.init_x, self.init_y


class EmaPTTQRules:
    """Quantizer, gradients, initial scales / thresholds of EMA-pTTQ (experiment_pTTQ_experimental.py)."""

    def quantize(self, kernel, w_p, w_n):
        """
        Function from inspired from https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py
        ATTENTION: it is not the same function as we change the method to quantize
        the weights.

        Return quantized weights of a layer.
        Only possible values of quantized weights are: {zero, w_p, -w_n}.
        """
        # Getting the pruned kernel
        if self.pruning_function_type == 'experimental':
            pruned_kernel = self.pruning_function(kernel, self.alpha, self.a, self.b, self.k, self.beta, layer_id=self._current_layer_id)
        else:
            pruned_kernel = self.pruning_function(kernel, self.alpha, self.a, self.b, self.k, self.beta)
        # Use epsilon threshold for ternary assignment to handle sigmoid leakage
        # (when EMA thresholds are small, sigmoid never reaches exact float32 zero)
        eps = 1e-6
        A = (pruned_kernel > eps).float()
        B = (pruned_kernel < -eps).float()
        return w_p*A + (-w_n*B)

    def get_grads(self, kernel_grad, kernel, w_p, w_n):
        """
        Function from: https://github.com/TropComplique/trained-ternary-quantization/blob/master/utils/quantization.py

        Arguments:
            kernel_grad: gradient with respect to quantized kernel.
            kernel: corresponding full precision kernel.
            w_p, w_n: scaling factors.
            t: hyperparameter for quantization.
        Returns:
            1. gradient for the full precision kernel.
            2. gradient for w_p.
            3. gradient for w_n.
            4. gradient for a
            5. gradient for b
            6. gradient for alpha
        """
        # Grads of w_p and w_n
        if self.pruning_function_type == 'experimental':
            pruned_kernel = self.pruning_function(kernel, self.alpha, self.a, self.b, self.k, self.beta, layer_id=self._current_layer_id)
        else:
            pruned_kernel = self.pruning_function(kernel, self.alpha, self.a, self.b, self.k, self.beta)
        # Use epsilon threshold for ternary assignment to handle sigmoid leakage
        eps = 1e-6
        A = (pruned_kernel > eps).float()
        B = (pruned_kernel < -eps).float()
        c = torch.ones(pruned_kernel.size()).to(self.device) - A - B
        grad_fp_kernel = w_p*A*kernel_grad + w_n*B*kernel_grad + 1.0*c*kernel_grad
        grad_wp = (A*kernel_grad).sum()
        grad_wn = (B*kernel_grad).sum()

        # Grads
        # NOTE: All threshold/alpha gradients are modulated by kernel_grad (loss gradient)
        # via straight-through estimation. Without this, dP/da is always >= 0, causing
        # thresholds to monotonically decrease and sparsity to collapse.
        if (self.pruning_function_type in ['manessi_asymmetric_pTTQ','experimental']): # Both these use stats based thresholds
            # Grads of the thresholds hyperparameters
            kernel_mean, kernel_std = kernel.mean(), kernel.std()
            delta_min = (kernel_mean + self.a*kernel_std).abs()
            delta_max = (kernel_mean + self.b*kernel_std).abs()
            grad_a = (kernel_grad * (
                            kernel_std*torch.heaviside((-kernel-delta_min).float(),  torch.tensor([0]).float().to(self.device) )\
                            - kernel_std*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))\
                            + kernel_std*delta_min*self.alpha*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min)))
                     )).sum()
            grad_b = (kernel_grad * (
                            -kernel_std*torch.heaviside((kernel-delta_max).float(),  torch.tensor([0]).float().to(self.device) )\
                            + kernel_std*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))\
                            - kernel_std*delta_max*self.alpha*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max)))
                     )).sum()
            # Grads of alpha
            grad_alpha = (kernel_grad * (
                        delta_max*(kernel-delta_max)*torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-delta_max)))\
                        + delta_min*(kernel+delta_min)*torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-delta_min)))
                        )).sum()

        elif (self.pruning_function_type in ['manessi_asymmetric','experimental_learned']): # Both these use learnable thresholds
            # Grads of a and b (loss-modulated via kernel_grad)
            grad_a = (kernel_grad * (
                        torch.heaviside((-kernel-self.a).float(),  torch.tensor([0]).float().to(self.device) )\
                        - torch.nn.functional.sigmoid(self.alpha*(-kernel-self.a))\
                        + self.a*self.alpha*torch.nn.functional.sigmoid(self.alpha*(-kernel-self.a))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-self.a)))
                     )).sum()
            grad_b = (kernel_grad * (
                        -torch.heaviside((kernel-self.b).float(),  torch.tensor([0]).float().to(self.device) )\
                        + torch.nn.functional.sigmoid(self.alpha*(kernel-self.b))\
                        - self.b*self.alpha*torch.nn.functional.sigmoid(self.alpha*(kernel-self.b))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-self.b)))
                     )).sum()
            # Grads of alpha
            grad_alpha = (kernel_grad * (
                        self.b*(kernel-self.b)*torch.nn.functional.sigmoid(self.alpha*(kernel-self.b))*(1-torch.nn.functional.sigmoid(self.alpha*(kernel-self.b)))\
                        + self.a*(kernel+self.a)*torch.nn.functional.sigmoid(self.alpha*(-kernel-self.a))*(1-torch.nn.functional.sigmoid(self.alpha*(-kernel-self.a)))
                        )).sum()
        elif self.pruning_function_type == 'experimental_v2':
            # --- Parameters from the pruning function's forward pass ---
            # self.a is t_min_factor, self.b is t_max_factor
            # self.alpha is the steepness parameter
            # k_value is the 'k' tempering factor from the pruning function
            # beta_value is the 'beta' for EMA from the pruning function

            # 1. Determine current_x_mean_for_ema and current_x_std_for_ema
            #    (as done in the forward pass of experimental_v2 based on kernel.ndim)
            if kernel.ndim == 2:
                _mean_stat = kernel.mean(dim=1).mean()
                _std_stat = kernel.std(dim=1).mean()
                # Add NaN handling for _std_stat as in the pruning function
                if torch.isnan(_std_stat) or _std_stat.item() == 0:
                     if _std_stat.item() != 0: # Was NaN
                         _mean_stat = kernel.mean() # Fallback for mean if std was NaN
                         _std_stat = kernel.std()
                if torch.isnan(_std_stat): _std_stat = torch.tensor(0.0, device=kernel.device)
            else:
                _mean_stat = kernel.mean()
                _std_stat = kernel.std()
            
            current_x_std_for_factors = _std_stat # This is the 'std' that self.a and self.b multiply

            # 2. Get the actual EMA delta values used in pruning (after k scaling)
            #    These must have been computed and stored or be accessible from the pruning function object.
            #    Let's assume they are available (e.g., from self.ema_delta_min_val, self.ema_delta_max_val 
            #    which would be k * pruning_function_pTTQ_experimental.ema_min, etc.)
            #    Or, more directly, get the EMA values and k:
            
            # k_value = self.parameters_exp.get('pruning_k_factor', 1) # Get k from experiment params
            # beta_value = self.parameters_exp.get('pruning_beta_ema', 0.9) # Get beta
            # For illustration, assume these are attributes or correctly fetched:
            # actual_k_val = self.k_val 
            # actual_beta_val = self.beta_val
            # actual_ema_min = pruning_function_pTTQ_experimental.ema_min
            # actual_ema_max = pruning_function_pTTQ_experimental.ema_max

            # For this example, let's assume you have access to the k, beta, and ema values used in the forward pass
            # For simplicity in this snippet, we'll just denote them:
            k_factor_from_forward = self.k # ... value of k used in forward pass ...
            beta_from_forward = self.beta # ... value of beta used in forward pass ...
            ema_min_from_forward = pruning_function_pTTQ_experimental.ema_min # Accessing the function's state
            ema_max_from_forward = pruning_function_pTTQ_experimental.ema_max

            eff_delta_min_in_pruning_formula = k_factor_from_forward * ema_min_from_forward
            eff_delta_max_in_pruning_formula = k_factor_from_forward * ema_max_from_forward

            # 3. Calculate gradients for self.a (t_min_factor) and self.b (t_max_factor)
            #    The structure is similar to your first block, but:
            #    - Replace `kernel_std` with `current_x_std_for_factors`.
            #    - Replace `delta_min` and `delta_max` in the formulas with 
            #      `eff_delta_min_in_pruning_formula` and `eff_delta_max_in_pruning_formula`.
            #    - Scale the entire sum by (1 - beta_from_forward) because self.a/self.b affect EMA via current sample.
            #    - Also scale by k_factor_from_forward because d(k*EMA)/d(current_sample) = k*(1-beta)

            # grad_a = (dL/dP * dP/d(eff_delta_min)) * k_factor * (1-beta) * sign(mean + a*std_for_factors) * std_for_factors
            # Your original grad_a formula for pTTQ effectively computes:
            # sum_elements [ (dL/dOutput_elem) * (dOutput_elem / d_factor_a) ]
            # where dOutput_elem/d_factor_a has kernel_std in it.

            # Adapting your formula structure for grad_a:
            # Note: The derivative terms should be with respect to eff_delta_min and eff_delta_max
            # The `kernel_std` multiplier in your original formula comes from d(delta_min)/da = std * sign(...)
            # So that should be `current_x_std_for_factors`
            
            # Term related to dP/d(eff_delta_min) multiplied by d(eff_delta_min)/da parts
            # This matches the form of the first block's grad_a calculation,
            # if delta_min there is replaced by eff_delta_min_in_pruning_formula
            # and kernel_std by current_x_std_for_factors.
            
            # Partial derivative of Loss w.r.t factor 'a' (t_min_factor)
            # Sum over elements of ( (dL/dRes_elem) * (dRes_elem / da) )
            # dRes_elem / da = (dRes_elem / d(eff_delta_min)) * (d(eff_delta_min) / da)
            # d(eff_delta_min) / da = k_factor * (1-beta) * sign(mean_stat + a*std_stat) * std_stat
            
            # Your original formula for grad_a calculates sum( (dL/dRes_elem) * (dRes_elem/d_eff_thresh_param_a))
            # where dRes_elem/d_eff_thresh_param_a has structure like:
            # std_factor * [ heaviside_term - sigmoid_term + combined_term ]

            grad_a_component_sum = (
                # Note: `eff_delta_min_in_pruning_formula` is used inside the sigmoid/heaviside
                current_x_std_for_factors * torch.heaviside((-kernel - eff_delta_min_in_pruning_formula), torch.tensor([0.0], device=kernel.device))
                - current_x_std_for_factors * torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula))
                + current_x_std_for_factors * eff_delta_min_in_pruning_formula * self.alpha * torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula)) * (1 - torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula)))
            ).sum() # This sum needs to be multiplied by dL/dRes and the sign term from d|...|/da

            # This part of your provided code for grad_a is complex and seems to be a direct sum of dL/da components.
            # To adapt it correctly, each instance of 'kernel_std' becomes 'current_x_std_for_factors'
            # and 'delta_min' becomes 'eff_delta_min_in_pruning_formula'.
            # Then, the result needs scaling by (1 - beta_from_forward). The k_factor is already part of eff_delta.

            # Let's assume self.a and self.b are the learnable parameters t_min and t_max for the pruning function
            # Let k_val and beta_val be the k and beta values used in the pruning function

            # Calculate delta_min_sample and delta_max_sample (non-EMA, non-abs, non-k version for derivative of abs)
            _delta_min_inner = _mean_stat + self.a * current_x_std_for_factors
            _delta_max_inner = _mean_stat + self.b * current_x_std_for_factors

            # Sign terms for the derivative of abs()
            _sign_min = torch.sign(_delta_min_inner)
            _sign_max = torch.sign(_delta_max_inner)
            
            # dL/d(eff_delta_min) parts:
            # Let g_res_eff_delta_min be Sum_elements [ (dL/dRes_elem) * (dRes_elem / d(eff_delta_min)) ]
            # Structure from first block: -(Heaviside) - Sigmoid + Delta*Alpha*Sig*(1-Sig) for negative side
            # (dL/dRes * dRes/d(eff_delta_min)) part related to negative weights:
            neg_contrib_to_grad_eff_delta_min = (
                -torch.heaviside((-kernel - eff_delta_min_in_pruning_formula), torch.tensor([0.0], device=kernel.device)) # dRelu(-x-D)/dD = -H(-x-D)*(-1) = H
                -torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula)) # from -D*sig(alpha*(-x-D)) -> -sig - D*sig'*alpha*(-1)
                + eff_delta_min_in_pruning_formula * self.alpha * torch.sigmoid(self.alpha*(-kernel-eff_delta_min_in_pruning_formula)) * (1-torch.sigmoid(self.alpha*(-kernel-eff_delta_min_in_pruning_formula)))
            ).sum() # This is a sum of dP/d(eff_delta_min) terms (assuming dL/dP is 1 or incorporated later)

            # grad_a = neg_contrib_to_grad_eff_delta_min * k_factor_from_forward * (1-beta_from_forward) * _sign_min * current_x_std_for_factors
            # This interpretation might be too simplistic. The original grad_a formula is likely already dL/da directly.

            # Loss-modulated gradients (multiplied by kernel_grad for STE)
            grad_a = (kernel_grad *
                current_x_std_for_factors * _sign_min * ( # from d|inner|/da = sign(inner)*std
                    -torch.heaviside((-kernel - eff_delta_min_in_pruning_formula), torch.tensor([0.0], device=kernel.device)) # d(P)/d(eff_delta_min) components
                    -torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula))
                    + eff_delta_min_in_pruning_formula * self.alpha * torch.sigmoid(self.alpha*(-kernel-eff_delta_min_in_pruning_formula))*(1-torch.sigmoid(self.alpha*(-kernel-eff_delta_min_in_pruning_formula)))
                )
            ).sum() * k_factor_from_forward * (1-beta_from_forward) # Chain rule through k and EMA

            grad_b = (kernel_grad *
                current_x_std_for_factors * _sign_max * ( # from d|inner|/db = sign(inner)*std
                    torch.heaviside((kernel - eff_delta_max_in_pruning_formula), torch.tensor([0.0], device=kernel.device)) # d(P)/d(eff_delta_max) components
                    +torch.sigmoid(self.alpha * (kernel - eff_delta_max_in_pruning_formula))
                    - eff_delta_max_in_pruning_formula * self.alpha * torch.sigmoid(self.alpha*(kernel-eff_delta_max_in_pruning_formula))*(1-torch.sigmoid(self.alpha*(kernel-eff_delta_max_in_pruning_formula)))
                )
            ).sum() * k_factor_from_forward * (1-beta_from_forward)

            # Grad of alpha (steepness) - loss-modulated
            # Corrected grad_alpha from derivation of P = A + D_max*sig(alpha*u1) - B - D_min*sig(alpha*u2)
            # dP/dalpha = D_max * sig'(alpha*u1)*u1 - D_min * sig'(alpha*u2)*u2
            # u1 = x - D_max, u2 = -x - D_min
            grad_alpha = (kernel_grad * (
                eff_delta_max_in_pruning_formula * (kernel - eff_delta_max_in_pruning_formula) * torch.sigmoid(self.alpha * (kernel - eff_delta_max_in_pruning_formula)) * (1 - torch.sigmoid(self.alpha * (kernel - eff_delta_max_in_pruning_formula)))
                - eff_delta_min_in_pruning_formula * (-kernel - eff_delta_min_in_pruning_formula) * torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula)) * (1 - torch.sigmoid(self.alpha * (-kernel - eff_delta_min_in_pruning_formula)))
            )).sum()

        else:
            raise ValueError("Pruning function {} is not valid".format(self.pruning_function_type))

        return grad_fp_kernel, grad_wp, grad_wn, grad_a, grad_b, grad_alpha

    def initial_scales(self, kernel):
        """
        Compute initial scaling factors w_p and w_n from FP weight statistics.

        With the default w_p=w_n=1.0, the quantized output magnitude is 3-6x larger
        than the FP output. This is fine for architectures with BatchNorm after every
        conv/linear (e.g., ResNet-50), because BN recomputes batch statistics during
        training and auto-corrects the scale. But architectures without post-layer
        normalization before skip connections (e.g., ConvNeXt) suffer catastrophic
        scale mismatch that compounds across blocks.

        Fix: Set w_p = mean of positive FP weights above threshold,
             w_n = mean of |negative FP weights| below threshold.
        This matches the quantized output scale to the FP output scale.
        """
        if not self.parameters_exp.get('smart_initial_scales', False):
            return 1.0, 1.0

        # Compute threshold using the same logic as pruning_function_pTTQ_experimental
        k_mean, k_std = kernel.mean(), kernel.std()
        delta = abs(k_mean + self.init_x * k_std)

        pos_mask = kernel > delta
        neg_mask = kernel < -delta

        w_p = kernel[pos_mask].mean().item() if pos_mask.any() else 1.0
        w_n = (-kernel[neg_mask]).mean().item() if neg_mask.any() else 1.0

        return w_p, w_n

    def initial_thresholds(self, kernel):
        return self.init_x, self.init_y
