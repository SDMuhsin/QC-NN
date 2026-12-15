"""Prompt templates of the LLM-Adapters commonsense protocol.

The two templates are copied CHARACTER FOR CHARACTER from LLM-Adapters
(github.com/AGI-Edgerunners/LLM-Adapters @ `LLM_ADAPTERS_COMMIT`):
`finetune.py::generate_prompt` (training) and `commonsense_evaluate.py::generate_prompt`
(evaluation).  They are NOT identical to each other -- the training preamble ends in
two spaces, the evaluation one in one, and the training template has an extra
indented blank line before `### Response:`.  Both quirks (and the 16-space
indentation that came from an indented triple-quoted string) are what every
published LLM-Adapters / DoRA / SVFT number was produced with, so they are kept.
"""

LLM_ADAPTERS_COMMIT = "816657208af4db747803f87ba40a4c71383fed7a"

_INDENT = " " * 16
_TRAIN_PREAMBLE_NO_INPUT = ("Below is an instruction that describes a task. "
                            "Write a response that appropriately completes the request.  ")
_TRAIN_PREAMBLE_WITH_INPUT = ("Below is an instruction that describes a task, paired with "
                              "an input that provides further context. Write a response "
                              "that appropriately completes the request. ")
_EVAL_PREAMBLE_NO_INPUT = ("Below is an instruction that describes a task. "
                           "Write a response that appropriately completes the request. ")


def train_prompt(instruction: str, input_text: str, output: str) -> str:
    """LLM-Adapters `finetune.py::generate_prompt`, verbatim."""
    if input_text:
        return (f"{_TRAIN_PREAMBLE_WITH_INPUT}\n\n"
                f"{_INDENT}### Instruction:\n{_INDENT}{instruction}\n{_INDENT}\n"
                f"{_INDENT}### Input:\n{_INDENT}{input_text}\n{_INDENT}\n"
                f"{_INDENT}### Response:\n{_INDENT}{output}")
    return (f"{_TRAIN_PREAMBLE_NO_INPUT}\n\n"
            f"{_INDENT}### Instruction:\n{_INDENT}{instruction}\n{_INDENT}\n"
            f"{_INDENT}### Response:\n{_INDENT}{output}")


def eval_prompt(instruction: str) -> str:
    """LLM-Adapters `commonsense_evaluate.py::generate_prompt` (no-input branch, the
    only one its test files reach), verbatim."""
    return (f"{_EVAL_PREAMBLE_NO_INPUT}\n\n"
            f"{_INDENT}### Instruction:\n{_INDENT}{instruction}\n\n"
            f"{_INDENT}### Response:\n{_INDENT}")
