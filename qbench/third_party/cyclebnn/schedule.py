# Vendored verbatim from https://github.com/fedeloper/CycleBNN (main.py)
# commit 24bea3cd76a104e5fca8d13eb772fbcd9efde360. The repository has no LICENSE file at this commit (all rights
# reserved by default; the code builds on ReCU / AdaBin / CPT, see the repository README).
# The function below is copied unchanged from main.py (the cyclic precision schedule, called before every training
# iteration with the iteration index after warm-up and the cycle length).  Only the imports are new: main.py runs its
# argument parser, logging set-up and wandb login at import time, so it cannot be imported.
# Do not edit: adapted only through qbench/methods/binary/cyclebnn.py.
import logging

import numpy as np


def cyclic_adjust_precision(args, _iter, cyclic_period):
    if args.is_cyclic_precision:
        assert len(args.cyclic_num_bits_schedule) == 2
        assert len(args.cyclic_num_grad_bits_schedule) == 2

        num_bit_min = args.cyclic_num_bits_schedule[0]
        num_bit_max = args.cyclic_num_bits_schedule[1]

        num_grad_bit_min = args.cyclic_num_grad_bits_schedule[0]
        num_grad_bit_max = args.cyclic_num_grad_bits_schedule[1]

        args.num_bits = np.rint(num_bit_min +
                                0.5 * (num_bit_max - num_bit_min) *
                                (1 + np.cos(np.pi * ((_iter % cyclic_period) / cyclic_period) + np.pi)))
        args.num_grad_bits = np.rint(num_grad_bit_min +
                                     0.5 * (num_grad_bit_max - num_grad_bit_min) *
                                     (1 + np.cos(np.pi * ((_iter % cyclic_period) / cyclic_period) + np.pi)))

        if _iter % args.eval_every == 0:
            logging.info('Iter [{}] num_bits = {} num_grad_bits = {} cyclic precision'.format(_iter, args.num_bits,
                                                                                                  args.num_grad_bits))
