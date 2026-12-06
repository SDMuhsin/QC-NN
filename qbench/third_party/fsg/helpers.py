# Vendored verbatim from https://github.com/two-tiger/FSG (meta_utils/helpers.py)
# commit 9559b30eb8f6fdedc2a67f905e4d202360dd77c5. The repository has no LICENSE file at this commit (all rights reserved
# by default; the code builds on csyhhu/MetaQuant, see the repository README).
# The functions below are copied unchanged from meta_utils/helpers.py.  ``get_layer`` (utils/miscellaneous.py in the
# source, which walks a list of attribute names / indices) is replaced by an adapter that resolves the qualified
# module name the benchmark stores as the layer index: ``net`` is a ``LayerTable``.
# Do not edit: adapted only through qbench/methods/binary/fsg.py.
from __future__ import annotations

from dataclasses import dataclass

import torch
from torch import nn


@dataclass
class LayerTable:
    """What the source functions read from ``net``: ``layer_name_list`` = ``[[name, name], ...]`` and the model."""

    layer_name_list: list[list[str]]
    model: nn.Module

    def parameters(self):
        return self.model.parameters()


def get_layer(net: LayerTable, layer_idx: str) -> nn.Module:
    """The layer whose qualified module name is ``layer_idx``."""
    return net.model.get_submodule(layer_idx)


def meta_fast_slow_gradient_generation(fast_meta_net, slow_meta_net, net, meta_method, history_grad=None, fix_meta=False, meta_hidden_state_dict=None, length=5):
    
    '''
    类似momentum这种具有历史信息的梯度被认为是slow grad使用SSM、LSTM建模；当前的梯度直接用FC进行建模
    '''

    fast_meta_grad_dict = dict()
    slow_meta_grad_dict = dict()
    new_meta_hidden_state_dict = dict()

    layer_name_list = net.layer_name_list # 这里把主网络的层名字都拿出来了

    for idx, layer_info in enumerate(layer_name_list):

        layer_name = layer_info[0] # 'layer2.6.conv2'
        layer_idx = layer_info[1] # ['layer2', 6, 'conv2']

        layer = get_layer(net, layer_idx)

        grad = layer.quantized_grads.data # 这里拿到这一层的梯度 (16,3,3,3)
        pre_quantized_weight = layer.pre_quantized_weight.data # 这里拿到这一层的权重大小 (16,3,3,3)
        bias = layer.bias # 这里拿到这一层的偏置

        if bias is not None:
            bias_grad = bias.grad.data.clone()
        else:
            bias_grad = None
            
        if meta_method in ['MetaFastAndSlow']:

            flatten_grad = grad.data.view(-1, 1)
            flatten_weight = pre_quantized_weight.data.view(-1, 1)
            
            # fast meta net
            if fix_meta:
                with torch.no_grad():
                    fast_meta_output = fast_meta_net(flatten_weight)
            else:
                fast_meta_output = fast_meta_net(flatten_weight)
            
            fast_meta_grad = flatten_grad * fast_meta_output
            
            # slow meta net

            grad_in = grad.data.view(1, -1, 1)
            weight_in = pre_quantized_weight.data.view(1, -1, 1)
            
            # padding_size = 200 - grad_in.shape[1] % 200
            # padding_weight = torch.cat([grad_in, torch.zeros(1, padding_size, 1).cuda()], dim=1)
            # grad_in = padding_weight.view(1, -1, 200) # 1, l, 200
            
            b,l,d = grad_in.shape
            
            if history_grad is not None and layer_name in history_grad:
                his_grad = history_grad[layer_name]
                # new_grad = 0.3 * his_grad + (1 - 0.3) * grad_in
                if length == 1:
                    his_grad = grad_in
                elif his_grad.shape[1]/l == length:
                    l_tmp = int(l*(length-1))
                    his_grad = torch.cat((his_grad[:,-l_tmp:,:], grad_in), 1)
                else:
                    his_grad = torch.cat((his_grad, grad_in), 1)
            else:
                his_grad = grad_in
                
            history_grad[layer_name] = his_grad
            if fix_meta:
                with torch.no_grad():
                    slow_meta_output = slow_meta_net(his_grad, idx)
            else:
                slow_meta_output = slow_meta_net(his_grad, idx)

            # slow_meta_output = slow_meta_output[:, -grad_in.shape[1]:, :].reshape(1, -1, 1)[:, :-padding_size, :]
            slow_meta_output = slow_meta_output[:, -grad_in.shape[1]:, :].view(1, -1, 1)
            # meta_grad = grad_in * slow_meta_output
            slow_meta_grad = slow_meta_output
            
        elif meta_method in ['MetaFastAndLSTM']:
            
            flatten_grad = grad.data.view(1, -1, 1) # (1,432,1)
            flatten_weight = pre_quantized_weight.data.view(1, -1, 1) # (1,432,1)

            if meta_hidden_state_dict is not None and layer_name in meta_hidden_state_dict:
                meta_hidden_state = meta_hidden_state_dict[layer_name]
            else:
                meta_hidden_state = None

            if fix_meta:
                with torch.no_grad():
                    slow_meta_output, hidden = slow_meta_net(flatten_weight, meta_hidden_state)
                    # meta_output, hidden = meta_net(flatten_grad, meta_hidden_state)
            else:
                # print(flatten_weight.shape)
                slow_meta_output, hidden = slow_meta_net(flatten_weight, meta_hidden_state)
                # meta_output, hidden = meta_net(flatten_grad, meta_hidden_state)

            new_meta_hidden_state_dict[layer_name] = tuple(h.detach() for h in hidden)

            slow_meta_grad = flatten_grad * slow_meta_output
            
            flatten_grad = grad.data.view(-1, 1)
            flatten_weight = pre_quantized_weight.data.view(-1, 1)
            
            # fast meta net
            if fix_meta:
                with torch.no_grad():
                    fast_meta_output = fast_meta_net(flatten_weight)
            else:
                fast_meta_output = fast_meta_net(flatten_weight)

            fast_meta_grad = flatten_grad * fast_meta_output
            
        
        elif meta_method in ['MetaMambaAndFC']:

            flatten_grad = grad.data.view(-1, 1)
            flatten_weight = pre_quantized_weight.data.view(-1, 1)
            
            # multi FC as slow meta net
            if fix_meta:
                with torch.no_grad():
                    slow_meta_output = slow_meta_net(flatten_weight)
            else:
                slow_meta_output = slow_meta_net(flatten_weight)

            slow_meta_grad = flatten_grad * slow_meta_output
            
            # Mamba as fast meta net

            grad_in = grad.data.view(1, -1, 1)
            weight_in = pre_quantized_weight.data.view(1, -1, 1)
            
            b,l,d = grad_in.shape
            
            if history_grad is not None and layer_name in history_grad:
                his_grad = history_grad[layer_name]
                # new_grad = 0.3 * his_grad + (1 - 0.3) * grad_in
                if his_grad.shape[1]/l == 5:
                    his_grad = torch.cat((his_grad[:,-l*4:,:], grad_in), 1)
                else:
                    his_grad = torch.cat((his_grad, grad_in), 1)
            else:
                his_grad = grad_in
                
            history_grad[layer_name] = his_grad

            if fix_meta:
                with torch.no_grad():
                    fast_meta_output = fast_meta_net(his_grad)
            else:
                fast_meta_output = fast_meta_net(his_grad)

            fast_meta_output = fast_meta_output[:, -grad_in.shape[1]:, :]
            # meta_grad = grad_in * slow_meta_output
            fast_meta_grad = fast_meta_output
            
        
        else:
            raise NotImplementedError

        # Reshape the flattened meta gradient into the original shape
        fast_meta_grad = fast_meta_grad.reshape(grad.shape)
        slow_meta_grad = slow_meta_grad.reshape(grad.shape)

        if bias is not None:
            fast_meta_grad_dict[layer_name] = (layer_idx, fast_meta_grad, bias_grad.data)
            slow_meta_grad_dict[layer_name] = (layer_idx, slow_meta_grad, bias_grad.data)
        else:
            fast_meta_grad_dict[layer_name] = (layer_idx, fast_meta_grad, None)
            slow_meta_grad_dict[layer_name] = (layer_idx, slow_meta_grad, None)

        # Assigned pre_quantized_grads with meta grad for weights update
        # layer.pre_quantized_grads = meta_grad.data.clone()


    return fast_meta_grad_dict, slow_meta_grad_dict, history_grad, new_meta_hidden_state_dict


def update_parameters(net, lr):
    for param in net.parameters():
        # if torch.sum(torch.abs(param.grad.data)) == 0:
        #     print('[Warning] Gradient is 0, missing assigned?')
        try:
            param.data.add_(-lr * param.grad.data)
        except:
            pass
