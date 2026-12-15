"""QC wiring of a (tiny, random) Llama on the CPU: coverage, QC proof of every layer, gradients, eval == stored v."""
import torch
from transformers import LlamaConfig, LlamaForCausalLM

from qbench.methods.qc.layer import qc_proof
from llmbench.qc_linear import QCLinear, convert_to_qc, qc_linear_layers, refresh_all


def _tiny() -> LlamaForCausalLM:
    torch.manual_seed(0)
    cfg = LlamaConfig(hidden_size=64, intermediate_size=128, num_hidden_layers=2, num_attention_heads=4,
                      num_key_value_heads=2, vocab_size=96, tie_word_embeddings=True)
    return LlamaForCausalLM(cfg).float()


def test_every_block_linear_is_qc_and_nothing_else():
    model = _tiny()
    stats = convert_to_qc(model, 8)
    assert stats["qc_linears"] == 7 * 2 and stats["decoder_blocks"] == 2
    assert not [n for n, m in model.named_modules() if type(m).__name__ == "Linear" and "layers." in n]
    assert isinstance(model.lm_head, torch.nn.Linear) and isinstance(model.model.embed_tokens, torch.nn.Embedding)
    assert 0 < stats["rel_err_mean"] < 1.5


def test_layers_are_qc_and_trainable():
    model = _tiny()
    convert_to_qc(model, 8)
    ids = torch.randint(0, 96, (2, 12))
    model.train()
    loss = model(input_ids=ids, labels=ids).loss
    loss.backward()
    layers = qc_linear_layers(model)
    assert all(layer.qc.theta.grad is not None and layer.scale.grad is not None for layer in layers)
    refresh_all(model)
    for layer in layers:
        assert qc_proof(layer.qc)["max_shifts"] <= 2
    model.eval()
    a = model(input_ids=ids).logits
    b = model(input_ids=ids).logits
    assert torch.equal(a, b)
    layer = layers[0]
    assert torch.equal(layer.effective_weight(), layer.scale[:, None] * layer.qc.get_weight()[:, :, 0, 0])
