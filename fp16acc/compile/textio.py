"""Text files of the chip bench (one record per line, no header, no comments):

  prog/prog.txt, img<I>/img.txt   host writes `<sel dec> <addr hex, 4 digits> <data: 32 hex digits>`
  img<I>/writes.txt               core map writes in hardware order
                                  `<map dec> <word dec> <col dec> <data: 32 hex digits>`
                                  (%032x of the 128-b word: channel 7 in the top digits)
  img<I>/logits.txt               100 signed decimal integers, class 0 first
  prog/timeout.txt                one decimal integer (cycles from h_go to the last logit, upper bound)
  prog/sched.txt                  the command stream, SCHED_FIELDS decimal integers per line separated by one space
                                  (kind 0 = cycle, 1 = barrier after pass `pas`, 2 = head; fields whose enable is 0
                                  and every field but kind / pas of a marker are 0)
"""
from .schedule import Cmd

SCHED_FIELDS = ("kind pas c pe_valid pe_first rd_en rd_map rd_word0 rd_word1 rd_word2 rd_rmask0 rd_rmask1 rd_rmask2 "
                "rd_tile rd_hl w_addr pe_capture pe_shift ln_vld tag_last tag_map tag_word tag_col ln_relu p_addr "
                "rs_en rs_map rs_word rs_col").split()


def write_lines(path, lines):
    with open(path, "w") as f:
        f.write("".join(s + "\n" for s in lines))


def read_lines(path):
    with open(path) as f:
        return f.read().splitlines()


def host_line(w):
    sel, addr, data = w
    return f"{sel} {addr:04x} {data:032x}"


def parse_host(line):
    sel, addr, data = line.split()
    return int(sel), int(addr, 16), int(data, 16)


def write_line(w):
    _, m, word, col, data, _ = w
    return f"{m} {word} {col} {data:032x}"


def sched_line(cmd):
    v = list(cmd[:7]) + list(cmd.rd_word) + list(cmd.rd_rmask) + list(cmd[9:])
    assert len(v) == len(SCHED_FIELDS)
    return " ".join(map(str, v))


def parse_sched(line):
    v = [int(s) for s in line.split()]
    assert len(v) == len(SCHED_FIELDS)
    return Cmd(*v[:7], tuple(v[7:10]), tuple(v[10:13]), *v[13:])


def write_host(path, writes):
    write_lines(path, map(host_line, writes))


def read_host(path):
    return [parse_host(s) for s in read_lines(path)]
