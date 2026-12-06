# Vendored verbatim from https://github.com/two-tiger/FSG (meta_utils/meta_network.py)
# commit 9559b30eb8f6fdedc2a67f905e4d202360dd77c5. The repository has no LICENSE file at this commit (all rights reserved
# by default; the code builds on csyhhu/MetaQuant, see the repository README).
# The classes below (FSG's slow and fast meta-networks of ``-meta MetaFastAndSlow`` on CIFAR) are copied unchanged from
# meta_utils/meta_network.py; only the imports are new (the source also imports S4 / S5 modules, unused by these two).
# ``mamba_ssm`` is the package the source requires (mamba-ssm 1.2.0.post1, see qbench/README.md for its installation).
# Do not edit: adapted only through qbench/methods/binary/fsg.py.
import torch
import torch.nn as nn
import torch.nn.functional as F
from mamba_ssm import Mamba


class MetaMambaHistory(nn.Module):
    
    def __init__(self, num_layers, d_model, d_state, d_conv, expand=4):
        super(MetaMambaHistory, self).__init__()
        # self.A = nn.Linear(400, d_model)
        # self.B = nn.Linear(d_model, 400)
        self.layer_embedding = nn.Embedding(num_layers, d_model)
        # self.layer_norm = nn.LayerNorm(1)
        # self.pre_map = nn.Sequential(nn.Linear(d_model, d_model*expand), nn.Tanh(), nn.Linear(d_model*expand, d_model), nn.Tanh())
        self.mamba = Mamba(d_model=d_model, d_state=d_state, d_conv=d_conv, expand=expand)
        # self.mamba_out = Mamba(d_model=d_model, d_state=d_state, d_conv=d_conv, expand=expand)
        
    def forward(self, x, layer_idx):
        
        # res = x
        
        # x = self.layer_norm(x)
        
        # x = self.A(x)
        idx = torch.LongTensor([layer_idx]).unsqueeze(0).cuda()
        layer_emb = self.layer_embedding(idx)
        x = torch.cat((layer_emb, x), dim=1)
        
        x = self.mamba(x)
        x = x[:,1:,:]
        
        # x = self.B(x)
        
        # x = x + res
        
        # x = self.mamba_out(x)
        
        return x


class MetaMultiFC(nn.Module):

    def __init__(self, hidden_size = 10, use_nonlinear=None):
        super(MetaMultiFC, self).__init__()

        self.linear1 = nn.Linear(in_features=1, out_features=hidden_size, bias=False)
        self.linear2 = nn.Linear(in_features=hidden_size, out_features=hidden_size, bias=False)
        self.linear3 = nn.Linear(in_features=hidden_size, out_features=1, bias=False)

        self.use_nonlinear = use_nonlinear

    def forward(self, x):

        x = self.linear1(x)
        if self.use_nonlinear == 'relu':
            x = F.relu(x)
        elif self.use_nonlinear == 'tanh':
            x = torch.tanh(x)
        x = self.linear2(x)
        if self.use_nonlinear == 'relu':
            x = F.relu(x)
        elif self.use_nonlinear == 'tanh':
            x = torch.tanh(x)
        x = self.linear3(x)

        return x
