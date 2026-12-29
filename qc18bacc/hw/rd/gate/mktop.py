#!/usr/bin/env python3
"""Generated top of the all-engines route gate: every built layer engine of the network (stem excluded), chained as in the network through
registered links (gate/harness.sv), one implementation run.

    python3 qc18bacc/hw/rd/gate/mktop.py GEN_DIR OUT.sv [--i8-npe 13,2,27] [--top gt_top] [--only b4.sc,b4.c2]

GEN_DIR/<layer>/gen.txt = the eng_bin / eng_hm generics written by tb/export_bin.py (binary passes b0-b5, b7 and b6.hm; PE count = rdpipe's at
T 3,628 by default).  The int8 passes of block 6 take their geometry from tb/run_eng.sh (the bench's generics) and their PE counts from --i8-npe
(b6.c1, b6.sc, b6.c2; default = rdpipe at T 3,628).  Streams of the network:
  ob -> in      c1 -> c2 inside a block, c2 -> next block's c1 (b6.c2 -> b7.c1: low 32 b of the 64 b word)
  ob -> 2 x in  input of a downsampling block (b1.c2 -> b2.c1 + b2.sc, b3.c2 -> b4.c1 + b4.sc, hm -> b6.c1 + b6.sc), one fork
  or -> rs      residual: sc -> c2 of the same block, c2 -> next block's c2 (identity blocks), per PE p < min(NPE) for binary pairs;
                b6.c2 (8 x 19 b) -> b7.c2 PE 0 (low 17 b of each lane)
  or -> in      b5.c2 PE 0 -> hm (group stream of the last binary block into the head)
Every other stream end is LFSR stimulus / registered observation (stem output, classifier input, binary PEs beyond the partner's count).
"""
import argparse
import os
import re

TB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tb")
BIN = ["b0.c1", "b0.c2", "b1.c1", "b1.c2", "b2.c1", "b2.sc", "b2.c2", "b3.c1", "b3.c2", "b4.c1", "b4.sc", "b4.c2", "b5.c1", "b5.c2", "b7.c1", "b7.c2"]
I8 = ["b6.c1", "b6.sc", "b6.c2"]
CHAIN = [("b0.c1", "b0.c2"), ("b0.c2", "b1.c1"), ("b1.c1", "b1.c2"), ("b2.c1", "b2.c2"), ("b2.c2", "b3.c1"), ("b3.c1", "b3.c2"), ("b4.c1", "b4.c2"),
         ("b4.c2", "b5.c1"), ("b5.c1", "b5.c2"), ("b6.c1", "b6.c2"), ("b6.c2", "b7.c1"), ("b7.c1", "b7.c2")]
FORK = [("b1.c2", "b2.c1", "b2.sc"), ("b3.c2", "b4.c1", "b4.sc"), ("b6.hm", "b6.c1", "b6.sc")]
RES = [("b0.c2", "b1.c2"), ("b2.sc", "b2.c2"), ("b2.c2", "b3.c2"), ("b4.sc", "b4.c2"), ("b4.c2", "b5.c2"), ("b6.sc", "b6.c2"), ("b6.c2", "b7.c2"), ("b5.c2", "b6.hm")]


def gen_bin(d, layer):
    t = open(os.path.join(d, layer, "gen.txt")).read().split()
    return {m[1]: int(m[2]) for m in (re.match(r"-G(\w+)=(\d+)", x) for x in t)}


def gen_i8():
    """b6.* generics of the eng_i8 bench (tb/run_eng.sh case table: G=... ; DHL=...)."""
    g = {}
    for m in re.finditer(r"(b6\.\w+)\)\s+G=\"([^\"]+)\";\s*DHL=(\d+)", open(os.path.join(TB, "run_eng.sh")).read()):
        g[m[1]] = {k: int(v) for k, v in re.findall(r"-G(\w+)=(\d+)", m[2])}
        g[m[1]]["DH"] = int(m[3])
    return g


def sig(layer):
    return layer.replace(".", "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("gen")
    ap.add_argument("out")
    ap.add_argument("--i8-npe", default="13,2,27")
    ap.add_argument("--top", default="gt_top")
    ap.add_argument("--only", help="comma-separated subset of the layers (smoke tests); streams between kept layers stay linked")
    a = ap.parse_args()
    G = {L: gen_bin(a.gen, L) for L in BIN + ["b6.hm"]}
    gi = gen_i8()
    for L, n in zip(I8, a.i8_npe.split(",")):
        G[L] = dict(gi[L], NPE=int(n))
    kind = {L: "bin" for L in BIN}
    kind.update({L: "i8" for L in I8})
    kind["b6.hm"] = "hm"
    order = [L for L in BIN[:14] + ["b6.hm"] + I8 + BIN[14:] if not a.only or L in a.only.split(",")]
    npe = {L: G[L].get("NPE", 1) for L in order}
    obw = {"bin": 32, "hm": 64, "i8": 64}
    orw = {L: (npe[L] * 136 if kind[L] == "bin" else 152) for L in order}
    rsw = orw
    inw = {"bin": 32, "hm": 136, "i8": 64}
    ext = {L: dict(IN=0, OB=0, RS=0, OR=0) for L in order}
    links = []
    nr = 0

    def rst():
        nonlocal nr
        nr += 1
        return f"rs[{nr - 1}]"

    for s, d in [e for e in CHAIN if set(e) <= set(order)]:
        ext[s]["OB"] = 1
        ext[d]["IN"] = 1
        S, D = sig(s), sig(d)
        w = obw[kind[d]] if kind[d] != "hm" else 136
        src = f"{S}_bd[{w - 1}:0]" if obw[kind[s]] >= w else f"{{{w - obw[kind[s]]}'d0, {S}_bd}}"
        links.append(f"    gt_link #(.W({w}), .GATE(1'b1)) u_lk_{S}_{D} (.clk, .rst_i({rst()}), .s_vld({S}_bv), .s_data({src}), .s_rdy({S}_br),\n"
                     f"        .d_vld({D}_iv), .d_data({D}_id), .d_rdy({D}_ir));")
    for s, d1, d2 in [e for e in FORK if set(e) <= set(order)]:
        ext[s]["OB"] = 1
        ext[d1]["IN"] = ext[d2]["IN"] = 1
        S, A, B = sig(s), sig(d1), sig(d2)
        w = obw[kind[s]]
        links.append(f"    logic [{w - 1}:0] fk_{S};\n"
                     f"    gt_fork #(.W({w})) u_fk_{S} (.clk, .rst_i({rst()}), .s_vld({S}_bv), .s_data({S}_bd), .s_rdy({S}_br), .a_vld({A}_iv), .b_vld({B}_iv),\n"
                     f"        .d_data(fk_{S}), .a_rdy({A}_ir), .b_rdy({B}_ir));\n"
                     f"    assign {A}_id = fk_{S}[{inw[kind[d1]] - 1}:0]; assign {B}_id = fk_{S}[{inw[kind[d2]] - 1}:0];")
    for s, d in [e for e in RES if set(e) <= set(order)]:
        S, D = sig(s), sig(d)
        ks, kd = kind[s], kind[d]
        if ks == "bin" and kd == "bin":
            nx = min(npe[s], npe[d])
            ext[s]["OR"] = ext[d]["RS"] = nx
            for p in range(nx):
                links.append(f"    gt_link #(.W(136), .GATE(1'b0)) u_lr_{S}_{D}_{p} (.clk, .rst_i({rst()}), .s_vld({S}_ov[{p}]), .s_data({S}_od[{p * 136} +: 136]),\n"
                             f"        .s_rdy({S}_or[{p}]), .d_vld({D}_sv[{p}]), .d_data({D}_sd[{p * 136} +: 136]), .d_rdy({D}_sr[{p}]));")
        elif ks == "i8" and kd == "i8":
            ext[s]["OR"] = ext[d]["RS"] = 1
            links.append(f"    gt_link #(.W(152), .GATE(1'b0)) u_lr_{S}_{D} (.clk, .rst_i({rst()}), .s_vld({S}_ov), .s_data({S}_od), .s_rdy({S}_or),\n"
                         f"        .d_vld({D}_sv), .d_data({D}_sd), .d_rdy({D}_sr));")
        elif ks == "i8":                                                  # b6.c2 (8 x 19) -> binary c2 PE 0 (8 x 17)
            ext[s]["OR"] = 1
            ext[d]["RS"] = 1
            sl = ", ".join(f"{S}_od[{19 * j + 16}:{19 * j}]" for j in reversed(range(8)))
            links.append(f"    gt_link #(.W(136), .GATE(1'b0)) u_lr_{S}_{D} (.clk, .rst_i({rst()}), .s_vld({S}_ov), .s_data({{{sl}}}), .s_rdy({S}_or),\n"
                         f"        .d_vld({D}_sv[0]), .d_data({D}_sd[135:0]), .d_rdy({D}_sr[0]));")
        else:                                                             # binary c2 PE 0 -> hm input
            ext[s]["OR"] = 1
            ext[d]["IN"] = 1
            links.append(f"    gt_link #(.W(136), .GATE(1'b0)) u_lr_{S}_{D} (.clk, .rst_i({rst()}), .s_vld({S}_ov[0]), .s_data({S}_od[135:0]), .s_rdy({S}_or[0]),\n"
                         f"        .d_vld({D}_iv), .d_data({D}_id), .d_rdy({D}_ir));")
    decl, body = [], []
    for k, L in enumerate(order):
        S, g, kd, e = sig(L), G[L], kind[L], ext[L]
        n = npe[L]
        if kd == "bin":
            decl.append(f"    logic {S}_iv, {S}_ir, {S}_bv, {S}_br; logic [31:0] {S}_id, {S}_bd; logic [{n - 1}:0] {S}_sv, {S}_sr, {S}_ov, {S}_or; "
                        f"logic [{n * 136 - 1}:0] {S}_sd, {S}_od;")
            ps = ", ".join(f".{p}({v})" for p, v in g.items())
            body.append(f"    gt_ebin #({ps}, .IN_EXT({e['IN']}), .OB_EXT({e['OB']}), .RS_NX({e['RS']}), .OR_NX({e['OR']}), .ROT({k})) u_{S} (\n"
                        f"        .clk, .rst_i({rst()}), .seed_i(sd[{k}]), .o(go[{k}]), .xin_vld({S}_iv), .xin_data({S}_id), .xin_rdy({S}_ir),\n"
                        f"        .xrs_vld({S}_sv), .xrs_data({S}_sd), .xrs_rdy({S}_sr), .xor_vld({S}_ov), .xor_data({S}_od), .xor_rdy({S}_or),\n"
                        f"        .xob_vld({S}_bv), .xob_data({S}_bd), .xob_rdy({S}_br));")
            if e["RS"] < n:
                decl.append(f"    assign {S}_sv[{n - 1}:{e['RS']}] = '0; assign {S}_sd[{n * 136 - 1}:{e['RS'] * 136}] = '0;")
            if e["OR"] < n:
                decl.append(f"    assign {S}_or[{n - 1}:{e['OR']}] = '0;")
        elif kd == "hm":
            decl.append(f"    logic {S}_iv, {S}_ir, {S}_bv, {S}_br; logic [135:0] {S}_id; logic [63:0] {S}_bd;")
            body.append(f"    gt_ehm #(.NG({g['NG']}), .NL({g['NL']}), .DH({g['DH']}), .IN_EXT({e['IN']}), .OB_EXT({e['OB']}), .ROT({k})) u_{S} (\n"
                        f"        .clk, .rst_i({rst()}), .seed_i(sd[{k}]), .o(go[{k}]), .xin_vld({S}_iv), .xin_data({S}_id), .xin_rdy({S}_ir),\n"
                        f"        .xob_vld({S}_bv), .xob_data({S}_bd), .xob_rdy({S}_br));")
        else:
            decl.append(f"    logic {S}_iv, {S}_ir, {S}_sv, {S}_sr, {S}_bv, {S}_br, {S}_ov, {S}_or; logic [63:0] {S}_id, {S}_bd; logic [151:0] {S}_sd, {S}_od;")
            ps = ", ".join(f".{p}({g[p]})" for p in ("KIND", "NPE", "K", "S", "W", "H", "NB", "NL", "DH"))
            body.append(f"    gt_ei8 #({ps}, .IN_EXT({e['IN']}), .RS_EXT({e['RS']}), .OB_EXT({e['OB']}), .OR_EXT({e['OR']}), .ROT({k})) u_{S} (\n"
                        f"        .clk, .rst_i({rst()}), .seed_i(sd[{k}]), .o(go[{k}]), .xin_vld({S}_iv), .xin_data({S}_id), .xin_rdy({S}_ir),\n"
                        f"        .xrs_vld({S}_sv), .xrs_data({S}_sd), .xrs_rdy({S}_sr), .xob_vld({S}_bv), .xob_data({S}_bd), .xob_rdy({S}_br),\n"
                        f"        .xor_vld({S}_ov), .xor_data({S}_od), .xor_rdy({S}_or));")
            if not e["RS"]:
                decl.append(f"    assign {S}_sv = 1'b0; assign {S}_sd = '0;")
            if not e["OR"]:
                decl.append(f"    assign {S}_or = 1'b0;")
        if not e["IN"]:
            decl.append(f"    assign {S}_iv = 1'b0; assign {S}_id = '0;")
        if not e["OB"]:
            decl.append(f"    assign {S}_br = 1'b0;")
    ne = len(order)
    hdr = (f"// generated by qc18bacc/hw/rd/gate/mktop.py {os.path.abspath(a.gen)} (--i8-npe {a.i8_npe}): all-engines route-gate top, {ne} engines, "
           f"{nr} reset replicas\n// engines: " + " ".join(f"{L}:{npe[L]}" for L in order) + "\n")
    top = f"""{hdr}module {a.top} (input logic clk, din, rstn_in, output logic dout);
    localparam int NE = {ne};
    localparam int NR = {nr};
    logic d1, d2, r1, r2;
    logic [NE-1:0] sd;
    (* keep = "true" *) logic [NR-1:0] rs;
    always_ff @(posedge clk) begin
        d1 <= din; d2 <= d1; r1 <= rstn_in; r2 <= r1;
        sd <= {{NE{{d2}}}}; rs <= {{NR{{r2}}}};
    end
    logic [31:0] go [NE];
{chr(10).join(decl)}
{chr(10).join(body)}
{chr(10).join(links)}
    logic [31:0] acc;
    logic [5:0]  f1;
    always_ff @(posedge clk) begin
        logic [31:0] x; x = '0;
        for (int k = 0; k < NE; k++) x ^= go[k];
        acc <= x;
        for (int i = 0; i < 5; i++) f1[i] <= ^acc[i * 6 +: 6];
        f1[5] <= ^acc[31:30];
        dout <= ^f1 ^ acc[31];
    end
endmodule
"""
    open(a.out, "w").write(top)
    print(f"MKTOP {a.out}: {ne} engines, {len(links)} link / fork instances, {nr} reset replicas")


main()
