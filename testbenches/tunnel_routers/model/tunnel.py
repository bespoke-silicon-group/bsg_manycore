#!/usr/bin/env python3
"""
Path model for bsg_manycore_hor_tunnel_router: 2x2 pods (16 x 8 compute tiles,
vcache rows above and below each pod), X ruche 2, Y ruche 2, plus two DMA rows
(66, 67) below the bottom pods.

Every pod E/W edge has a column of stock dims-3 edge routers at
x_v = first_col-1 (W) / last_col+1 (E). Their outward outputs (P, W, RW or
P, E, RE) and the R-1 ruche lanes that pass over them are merged into ONE
tunnel per network per row. The tunnel feeds the neighbour pod's edge router
P input (inner edge) or an accelerator (outer edge).

Interior: stock dims-4 routers, fwd XY / rev YX, vcache rows with E/W/RE/RW
stubbed. Y is transparent here (one column from the top pods through the
DMA rows); tunnel_y.py replaces that with vertical tunnels.

For every (source, destination) pair in both networks the model walks the
packet hop by hop through the stock decoder and the router's connection
matrix, records failures (no route, stubbed or unconnected port, dangling
link, tied-off tunnel, misdelivery), and checks that the channel dependency
graph is acyclic.

Variants (expected result):
  a_stock  : inner-edge columns chain N/S like the outer ones   (fwd fails)
  a_unstub : a_stock, boundary vcache E/W un-stubbed            (fwd fails)
  b_mode   : inner_edge_i strap: inner-edge N/S go into the tunnel,
             inner chain cut                                   (0 failures)
  b_novc   : b_mode, no edge routers on vcache rows             (0 failures)

  python3 tunnel.py [variant ...]      # about 20 s per variant
"""
import sys
from collections import defaultdict

P, W, E, N, S, RW, RE, RN, RS = range(9)
PN = ['P', 'W', 'E', 'N', 'S', 'RW', 'RE', 'RN', 'RS']
RX = 2
RY = 2
XW = 7
YW = 7


def mat(rows):
    # rows listed MSB-first (highest output index first), each row MSB-first
    n = len(rows)
    m = {}
    for i, r in enumerate(rows):
        out = n - 1 - i
        for b, c in enumerate(r):
            inp = n - 1 - b
            m[(out, inp)] = (c == '1')
    return m


FULL_XY = mat(['010001000', '100010000', '000100001', '001000001', '000001111',
               '000010111', '000100011', '001000101', '110011111'])
FULL_YX = mat(['010000001', '100000001', '000100010', '001000100', '010001001',
               '100010001', '000011011', '000011101', '001111111'])
HALF_XY = mat(['0100001', '1000001', '0001111', '0010111', '0100011', '1000101', '0011111'])
HALF_YX = mat(['0100010', '1000100', '0001001', '0010001', '0011011', '0011101', '1111111'])


def decode(net, dims, mx, my, dx, dy, frm):
    xo = 1 if net == 'fwd' else 0
    xeq, yeq = dx == mx, dy == my
    xgt, ygt = dx > mx, dy > my
    xlt, ylt = not xgt and not xeq, not ygt and not yeq
    req = set()
    if xeq and yeq:
        req.add(P)
    # X (ruche always on here)
    if xo:
        rec = mx + RX
        send_rw = (mx > RX) and (dx < mx - RX)
        send_re = (rec < (1 << XW)) and (dx > rec)
        if xlt and not send_rw: req.add(W)
        if send_rw: req.add(RW)
        if xgt and not send_re: req.add(E)
        if send_re: req.add(RE)
    else:
        dxp = (dx - mx) % RX
        dxn = (mx - dx) % RX
        if frm in (S, N, P):
            if yeq and xlt: req.add(W)
            if yeq and xgt: req.add(E)
        elif frm == W:
            if yeq and xgt: req.add(RE if dxp == 0 else E)
        elif frm == E:
            if yeq and xlt: req.add(RW if dxn == 0 else W)
        elif frm == RW:
            if yeq and xgt: req.add(RE)
        elif frm == RE:
            if yeq and xlt: req.add(RW)
    # Y
    if dims == 4:
        if xo == 0:
            rsc = my + RY
            send_rn = (my > RY) and (dy < my - RY)
            send_rs = (rsc < (1 << YW)) and (dy > rsc)
            if ylt and not send_rn: req.add(N)
            if send_rn: req.add(RN)
            if ygt and not send_rs: req.add(S)
            if send_rs: req.add(RS)
        else:
            dyp = (dy - my) % RY
            dyn = (my - dy) % RY
            if frm in (E, W, P):
                if xeq and ylt: req.add(N)
                if xeq and ygt: req.add(S)
            elif frm == N:
                if xeq and ygt: req.add(RS if dyp == 0 else S)
            elif frm == S:
                if xeq and ylt: req.add(RN if dyn == 0 else N)
            elif frm == RN:
                if xeq and ygt: req.add(RS)
            elif frm == RS:
                if xeq and ylt: req.add(RN)
    else:
        if xo == 0:
            if ylt: req.add(N)
            if ygt: req.add(S)
        else:
            if xeq and ylt: req.add(N)
            if xeq and ygt: req.add(S)
    assert len(req) <= 1, (net, dims, mx, my, dx, dy, frm, req)
    return req.pop() if req else None


def build(variant):
    """Return (routers, links, endpoints).
    routers[id] = dict(x, y, dims, stub:set)
    links[(id, out)] = ('r', id2, in) | ('tunnel', tid) | ('ep', (x,y)) | None
    tunnels[tid] = ('r', id, P) | ('ep', (x,y)) | None
    """
    rows_k = [[14, 15] + list(range(16, 32)) + [32, 33],
              [46, 47] + list(range(48, 64)) + [64, 65]]
    vc_rows = {14, 15, 32, 33, 46, 47, 64, 65}
    dma_rows = [66, 67]
    col_rows = rows_k[0] + rows_k[1] + dma_rows   # physical order, top->bottom
    routers = {}
    links = {}
    tunnels = {}
    eps = {}  # (x,y) -> kind

    # interior tiles
    for x in range(8, 24):
        for y in col_rows:
            stub = set()
            kind = 'compute'
            if y in vc_rows:
                kind = 'vcache'
                stub = {W, E, RW, RE}
                if variant == 'a_unstub':
                    if x in (8, 16): stub.discard(W)
                    if x in (15, 23): stub.discard(E)
            elif y in dma_rows:
                kind = 'dma'
            routers[('t', x, y)] = dict(x=x, y=y, dims=4, stub=stub, kind=kind)
            eps[(x, y)] = kind

    # Y wiring for interior columns (transparent across gap and into DMA rows)
    for x in range(8, 24):
        for i, y in enumerate(col_rows):
            rid = ('t', x, y)
            links[(rid, N)] = ('r', ('t', x, col_rows[i - 1]), S) if i >= 1 else None
            links[(rid, S)] = ('r', ('t', x, col_rows[i + 1]), N) if i + 1 < len(col_rows) else None
            links[(rid, RN)] = ('r', ('t', x, col_rows[i - RY]), RS) if i >= RY else None
            links[(rid, RS)] = ('r', ('t', x, col_rows[i + RY]), RN) if i + RY < len(col_rows) else None

    # edges: (pc, side) -> x_v ; inner/outer
    def xv(pc, side):
        return 8 * pc - 1 if side == 'w' else 8 * pc + 8

    edges = []
    for k in (0, 1):
        for pc in (1, 2):
            for side in ('w', 'e'):
                outer = (pc == 1 and side == 'w') or (pc == 2 and side == 'e')
                edges.append((k, pc, side, outer))

    # X wiring within each pod row segment, and edge routers
    def row_seg_wire(y, cols, west_edge, east_edge):
        """cols = list of interior x in this segment. west_edge/east_edge = edge router ids or None."""
        for j, x in enumerate(cols):
            rid = ('t', x, y)
            # local
            if j + 1 < len(cols):
                links[(rid, E)] = ('r', ('t', cols[j + 1], y), W)
            else:
                links[(rid, E)] = ('r', east_edge, W) if east_edge else None
            if j >= 1:
                links[(rid, W)] = ('r', ('t', cols[j - 1], y), E)
            else:
                links[(rid, W)] = ('r', west_edge, E) if west_edge else None
            # ruche east: lands at j+RX
            tgt = j + RX
            if tgt < len(cols):
                links[(rid, RE)] = ('r', ('t', cols[tgt], y), RW)
            elif tgt == len(cols):
                links[(rid, RE)] = ('r', east_edge, RW) if east_edge else None
            else:
                links[(rid, RE)] = ('tunnel', ('T', east_edge)) if east_edge else None  # passing lane
            tgt = j - RX
            if tgt >= 0:
                links[(rid, RW)] = ('r', ('t', cols[tgt], y), RE)
            elif tgt == -1:
                links[(rid, RW)] = ('r', west_edge, RE) if west_edge else None
            else:
                links[(rid, RW)] = ('tunnel', ('T', west_edge)) if west_edge else None
        if west_edge:
            links[(west_edge, E)] = ('r', ('t', cols[0], y), W)
            links[(west_edge, RE)] = ('r', ('t', cols[RX - 1], y), RW)
            for o in (P, W, RW):
                links[(west_edge, o)] = ('tunnel', ('T', west_edge))
        if east_edge:
            links[(east_edge, W)] = ('r', ('t', cols[-1], y), E)
            links[(east_edge, RW)] = ('r', ('t', cols[-RX], y), RE)
            for o in (P, E, RE):
                links[(east_edge, o)] = ('tunnel', ('T', east_edge))

    edge_cols = {}  # (k_or_dma, pc, side) -> list of (y, rid)
    for (k, pc, side, outer) in edges:
        lst = []
        for y in rows_k[k]:
            if variant == 'b_novc' and y in vc_rows:
                continue
            rid = ('e', k, pc, side, y)
            routers[rid] = dict(x=xv(pc, side), y=y, dims=3, stub=set(), kind='edge',
                                outer=outer, side=side, pc=pc, k=k)
            lst.append((y, rid))
        edge_cols[(k, pc, side)] = lst
    # DMA-row edge routers at x=7 and x=24 (part of DMA block), tunnel tied
    for side, x in (('w', 7), ('e', 24)):
        lst = []
        for y in dma_rows:
            rid = ('e', 'dma', 0, side, y)
            routers[rid] = dict(x=x, y=y, dims=3, stub=set(), kind='edge', outer=True,
                                side=side, pc=0, k='dma')
            lst.append((y, rid))
        edge_cols[('dma', 0, side)] = lst

    for k in (0, 1):
        for y in rows_k[k]:
            for pc in (1, 2):
                cols = list(range(8 * pc, 8 * pc + 8))
                novc = variant == 'b_novc' and y in vc_rows
                row_seg_wire(y, cols, None if novc else ('e', k, pc, 'w', y), None if novc else ('e', k, pc, 'e', y))
    for y in dma_rows:
        row_seg_wire(y, list(range(8, 24)), ('e', 'dma', 0, 'w', y), ('e', 'dma', 0, 'e', y))

    # tunnel destinations
    for rid, r in routers.items():
        if r['kind'] != 'edge':
            continue
        tid = ('T', rid)
        if r['k'] == 'dma':
            tunnels[tid] = None
            continue
        if r['outer']:
            if r['y'] in vc_rows:
                tunnels[tid] = None
            else:
                tunnels[tid] = ('ep', (r['x'], r['y']))
                eps[(r['x'], r['y'])] = 'accel'
        else:
            # inner: TL-east <-> TR-west (same k, same y)
            if r['side'] == 'e':
                tunnels[tid] = ('r', ('e', r['k'], 2, 'w', r['y']), P)
            else:
                tunnels[tid] = ('r', ('e', r['k'], 1, 'e', r['y']), P)

    # edge column N/S chains
    def chain(lst_all):
        for i, (y, rid) in enumerate(lst_all):
            links[(rid, N)] = ('r', lst_all[i - 1][1], S) if i >= 1 else None
            links[(rid, S)] = ('r', lst_all[i + 1][1], N) if i + 1 < len(lst_all) else None

    # outer west: (0,1,w)+(1,1,w)+dma w ; outer east: (0,2,e)+(1,2,e)+dma e
    chain(edge_cols[(0, 1, 'w')] + edge_cols[(1, 1, 'w')] + edge_cols[('dma', 0, 'w')])
    chain(edge_cols[(0, 2, 'e')] + edge_cols[(1, 2, 'e')] + edge_cols[('dma', 0, 'e')])
    if variant in ('a_stock', 'a_unstub'):
        chain(edge_cols[(0, 1, 'e')] + edge_cols[(1, 1, 'e')])
        chain(edge_cols[(0, 2, 'w')] + edge_cols[(1, 2, 'w')])
    else:
        for key in ((0, 1, 'e'), (1, 1, 'e'), (0, 2, 'w'), (1, 2, 'w')):
            for y, rid in edge_cols[key]:
                links[(rid, N)] = ('tunnel', ('T', rid))
                links[(rid, S)] = ('tunnel', ('T', rid))
    return routers, links, tunnels, eps


def walk(net, routers, links, tunnels, src_rid, src_in, dst, cdg, fails, tag):
    """Walk a packet from router src_rid input src_in to dst=(x,y). Records CDG edges."""
    rid, frm = src_rid, src_in
    prev_ch = None
    for _ in range(400):
        r = routers[rid]
        out = decode(net, r['dims'], r['x'], r['y'], dst[0], dst[1], frm)
        if out is None:
            fails.append((tag, 'no-route', rid, PN[frm]))
            return
        m = (FULL_XY if net == 'fwd' else FULL_YX) if r['dims'] == 4 else (HALF_XY if net == 'fwd' else HALF_YX)
        if out in r['stub'] or frm in r['stub']:
            fails.append((tag, 'stubbed', rid, PN[frm], PN[out]))
            return
        if not m[(out, frm)]:
            fails.append((tag, 'matrix', rid, PN[frm], PN[out]))
            return
        ch = (rid, out)
        if prev_ch is not None:
            cdg[prev_ch].add(ch)
        prev_ch = ch
        if out == P and r['kind'] != 'edge':
            if (r['x'], r['y']) != dst:
                fails.append((tag, 'misdeliver', rid))
            return
        l = links.get((rid, out))
        if l is None:
            fails.append((tag, 'dangling', rid, PN[out]))
            return
        if l[0] == 'tunnel':
            tch = l[1]
            cdg[prev_ch].add(tch)
            prev_ch = tch
            t = tunnels[tch]
            if t is None:
                fails.append((tag, 'tunnel-tied', rid, PN[out]))
                return
            if t[0] == 'ep':
                if t[1] != dst:
                    fails.append((tag, 'misdeliver-accel', rid, t[1]))
                return
            rid, frm = t[1], t[2]
            continue
        _, rid, frm = l
    fails.append((tag, 'loop', src_rid))


def acyclic(cdg):
    color = {}
    for s in list(cdg):
        if s in color:
            continue
        stack = [(s, iter(cdg[s]))]
        color[s] = 1
        while stack:
            n, it = stack[-1]
            nxt = next(it, None)
            if nxt is None:
                color[n] = 2
                stack.pop()
                continue
            c = color.get(nxt, 0)
            if c == 1:
                return False, (n, nxt)
            if c == 0:
                color[nxt] = 1
                stack.append((nxt, iter(cdg.get(nxt, ()))))
    return True, None


def main(variant):
    routers, links, tunnels, eps = build(variant)
    # injection point for each endpoint: (router, input port)
    inj = {}
    for (x, y), kind in eps.items():
        if kind == 'accel':
            # accel injects through its tunnel into the outer edge router P
            for rid, r in routers.items():
                if r['kind'] == 'edge' and r['outer'] and r['x'] == x and r['y'] == y and r['k'] != 'dma':
                    inj[(x, y)] = (rid, P)
        else:
            inj[(x, y)] = (('t', x, y), P)
    req = [e for e, k in eps.items() if k != 'vcache']
    allep = list(eps)
    res = {}
    for net in ('fwd', 'rev'):
        cdg = defaultdict(set)
        fails = []
        n = 0
        if net == 'fwd':
            pairs = ((s, d) for s in req for d in allep if s != d)
        else:
            pairs = ((s, d) for s in allep for d in req if s != d)
        for s, d in pairs:
            rid, pin = inj[s]
            walk(net, routers, links, tunnels, rid, pin, d, cdg, fails, (s, d))
            n += 1
        ok, cyc = acyclic(cdg)
        res[net] = (n, fails, ok, cyc)
    print(f"== {variant}: endpoints={len(eps)} (accel={sum(1 for k in eps.values() if k=='accel')})")
    for net, (n, fails, ok, cyc) in res.items():
        kinds = defaultdict(int)
        for f in fails:
            kinds[f[1]] += 1
        print(f"  {net}: {n} pairs, {len(fails)} failures {dict(kinds)}, CDG acyclic={ok}")
        for f in fails[:4]:
            print("     e.g.", f)


if __name__ == '__main__':
    for v in (sys.argv[1:] or ['a_stock', 'a_unstub', 'b_mode', 'b_novc']):
        main(v)
