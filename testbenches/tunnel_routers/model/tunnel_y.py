#!/usr/bin/env python3
"""
Path model for bsg_manycore_ver_tunnel_router together with the hor one:
2x2 pods + DMA block with tunnels on all four pod edges. Same tiles, decoder,
checks and output as tunnel.py.

E/W: as tunnel.py b_novc (hor edge routers on compute rows only, inner strap,
outer chain + corner links, accelerators on outer compute rows).

N/S: every pod column has a vertical edge router at y_v = first_row-1 (N) and
last_row+1 (S): stock dims-4 router, RE/RW stubbed, inward local + inward ruche
into the pod, and P + outward local + outward ruche + W + E + the R-1 pass-over
lanes all merged into one tunnel per network per column. No E/W chain.
Y ruche stops at pod boundaries; packets are routed fresh from P after a crossing.

Vertical tunnels (y values for y_funnel):
  TL-N/TR-N (y 13): tied off (nothing attached).
  TL-S <-> BL-N, TR-S <-> BR-N (y 34 <-> 45): coordinate gap, no duplicates.
  BL-S/BR-S (y 66) <-> DMA-N (y 65): the DMA block is a mini-pod (rows 66, 67)
    with its own north vertical edge routers; both sides duplicate a real row.
Traffic: all-to-all as in tunnel.py, plus vcache <-> DMA in the same column.

Variants (expected result):
  y_funnel : as above                                           (0 failures)
  y_noEW   : vertical edge routers have no W/E outputs into the tunnel
             (rev fails: responses to the first DMA row dangle)
  y_gap13  : y_funnel with the bottom pods and the DMA block one row lower,
             an odd gap between the pod rows                    (0 failures)

  python3 tunnel_y.py [variant ...]    # about 20 s per variant
"""
import sys
from collections import defaultdict
from tunnel import (P, W, E, N, S, RW, RE, RN, RS, PN, RX, RY, acyclic, walk)


def build(variant):
    sh = 1 if variant == 'y_gap13' else 0
    top = list(range(14, 34))
    bot = list(range(46 + sh, 66 + sh))
    rows_k = [top, bot]
    vc_rows = set(top[:2] + top[-2:] + bot[:2] + bot[-2:])
    dma_rows = [66 + sh, 67 + sh]
    routers, links, tunnels, eps = {}, {}, {}, {}

    # interior tiles (pods + DMA block)
    for x in range(8, 24):
        for y in rows_k[0] + rows_k[1] + dma_rows:
            stub, kind = set(), 'compute'
            if y in vc_rows:
                kind, stub = 'vcache', {W, E, RW, RE}
            elif y in dma_rows:
                kind = 'dma'
            routers[('t', x, y)] = dict(x=x, y=y, dims=4, stub=stub, kind=kind)
            eps[(x, y)] = kind

    # vertical edge routers
    vstub = {RE, RW}
    ver = {}   # (block, x, 'n'|'s') -> rid ; block = 0,1 (pod row) or 'dma'
    for k in (0, 1):
        for x in range(8, 24):
            for side, y in (('n', rows_k[k][0] - 1), ('s', rows_k[k][-1] + 1)):
                rid = ('v', k, x, side)
                routers[rid] = dict(x=x, y=y, dims=4, stub=vstub, kind='edge', axis='y')
                ver[(k, x, side)] = rid
    for x in range(8, 24):
        rid = ('v', 'dma', x, 'n')
        routers[rid] = dict(x=x, y=dma_rows[0] - 1, dims=4, stub=vstub, kind='edge', axis='y')
        ver[('dma', x, 'n')] = rid

    def col_wire(x, rows, vn, vs):
        """Y wiring of one column of one block; vn/vs vertical edge router ids or None."""
        n = len(rows)
        for i, y in enumerate(rows):
            rid = ('t', x, y)
            links[(rid, N)] = ('r', ('t', x, rows[i - 1]), S) if i >= 1 else (('r', vn, S) if vn else None)
            links[(rid, S)] = ('r', ('t', x, rows[i + 1]), N) if i + 1 < n else (('r', vs, N) if vs else None)
            if i >= RY:
                links[(rid, RN)] = ('r', ('t', x, rows[i - RY]), RS)
            elif i == RY - 1:
                links[(rid, RN)] = ('r', vn, RS) if vn else None
            else:
                links[(rid, RN)] = ('tunnel', ('T', vn)) if vn else None   # pass-over lane
            if i + RY < n:
                links[(rid, RS)] = ('r', ('t', x, rows[i + RY]), RN)
            elif i + RY == n:
                links[(rid, RS)] = ('r', vs, RN) if vs else None
            else:
                links[(rid, RS)] = ('tunnel', ('T', vs)) if vs else None
        if vn:
            links[(vn, S)] = ('r', ('t', x, rows[0]), N)
            links[(vn, RS)] = ('r', ('t', x, rows[RY - 1]), RN)
            outs = (P, N, RN) + (() if variant == 'y_noEW' else (W, E))
            for o in outs:
                links[(vn, o)] = ('tunnel', ('T', vn))
        if vs:
            links[(vs, N)] = ('r', ('t', x, rows[-1]), S)
            links[(vs, RN)] = ('r', ('t', x, rows[-RY]), RS)
            outs = (P, S, RS) + (() if variant == 'y_noEW' else (W, E))
            for o in outs:
                links[(vs, o)] = ('tunnel', ('T', vs))

    for x in range(8, 24):
        for k in (0, 1):
            col_wire(x, rows_k[k], ver[(k, x, 'n')], ver[(k, x, 's')])
        col_wire(x, dma_rows, ver[('dma', x, 'n')], None)

    # vertical tunnels
    for x in range(8, 24):
        tunnels[('T', ver[(0, x, 'n')])] = None
        tunnels[('T', ver[(0, x, 's')])] = ('r', ver[(1, x, 'n')], P)
        tunnels[('T', ver[(1, x, 'n')])] = ('r', ver[(0, x, 's')], P)
        tunnels[('T', ver[(1, x, 's')])] = ('r', ver[('dma', x, 'n')], P)
        tunnels[('T', ver[('dma', x, 'n')])] = ('r', ver[(1, x, 's')], P)

    # ---- E/W: same as tunnel.py b_novc ----
    def xv(pc, side):
        return 8 * pc - 1 if side == 'w' else 8 * pc + 8

    def row_seg_wire(y, cols, west_edge, east_edge):
        for j, x in enumerate(cols):
            rid = ('t', x, y)
            links[(rid, E)] = ('r', ('t', cols[j + 1], y), W) if j + 1 < len(cols) else \
                (('r', east_edge, W) if east_edge else None)
            links[(rid, W)] = ('r', ('t', cols[j - 1], y), E) if j >= 1 else \
                (('r', west_edge, E) if west_edge else None)
            tgt = j + RX
            if tgt < len(cols):
                links[(rid, RE)] = ('r', ('t', cols[tgt], y), RW)
            elif tgt == len(cols):
                links[(rid, RE)] = ('r', east_edge, RW) if east_edge else None
            else:
                links[(rid, RE)] = ('tunnel', ('T', east_edge)) if east_edge else None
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

    edge_cols = {}
    for k in (0, 1):
        for pc in (1, 2):
            for side in ('w', 'e'):
                outer = (pc == 1 and side == 'w') or (pc == 2 and side == 'e')
                lst = []
                for y in rows_k[k]:
                    if y in vc_rows:
                        continue
                    rid = ('e', k, pc, side, y)
                    routers[rid] = dict(x=xv(pc, side), y=y, dims=3, stub=set(), kind='edge',
                                        axis='x', outer=outer, side=side, pc=pc, k=k)
                    lst.append((y, rid))
                edge_cols[(k, pc, side)] = lst
    for side, x in (('w', 7), ('e', 24)):
        lst = []
        for y in dma_rows:
            rid = ('e', 'dma', 0, side, y)
            routers[rid] = dict(x=x, y=y, dims=3, stub=set(), kind='edge', axis='x',
                                outer=True, side=side, pc=0, k='dma')
            lst.append((y, rid))
        edge_cols[('dma', 0, side)] = lst

    for k in (0, 1):
        for y in rows_k[k]:
            for pc in (1, 2):
                cols = list(range(8 * pc, 8 * pc + 8))
                novc = y in vc_rows
                row_seg_wire(y, cols, None if novc else ('e', k, pc, 'w', y),
                             None if novc else ('e', k, pc, 'e', y))
    for y in dma_rows:
        row_seg_wire(y, list(range(8, 24)), ('e', 'dma', 0, 'w', y), ('e', 'dma', 0, 'e', y))

    for rid, r in routers.items():
        if r['kind'] != 'edge' or r['axis'] != 'x':
            continue
        tid = ('T', rid)
        if r['k'] == 'dma':
            tunnels[tid] = None
        elif r['outer']:
            tunnels[tid] = ('ep', (r['x'], r['y']))
            eps[(r['x'], r['y'])] = 'accel'
        elif r['side'] == 'e':
            tunnels[tid] = ('r', ('e', r['k'], 2, 'w', r['y']), P)
        else:
            tunnels[tid] = ('r', ('e', r['k'], 1, 'e', r['y']), P)

    def chain(lst_all):
        for i, (y, rid) in enumerate(lst_all):
            links[(rid, N)] = ('r', lst_all[i - 1][1], S) if i >= 1 else None
            links[(rid, S)] = ('r', lst_all[i + 1][1], N) if i + 1 < len(lst_all) else None

    chain(edge_cols[(0, 1, 'w')] + edge_cols[(1, 1, 'w')] + edge_cols[('dma', 0, 'w')])
    chain(edge_cols[(0, 2, 'e')] + edge_cols[(1, 2, 'e')] + edge_cols[('dma', 0, 'e')])
    for key in ((0, 1, 'e'), (1, 1, 'e'), (0, 2, 'w'), (1, 2, 'w')):
        for y, rid in edge_cols[key]:
            links[(rid, N)] = ('tunnel', ('T', rid))
            links[(rid, S)] = ('tunnel', ('T', rid))
    return routers, links, tunnels, eps


def main(variant):
    routers, links, tunnels, eps = build(variant)
    inj = {}
    for (x, y), kind in eps.items():
        if kind == 'accel':
            for rid, r in routers.items():
                if r['kind'] == 'edge' and r['axis'] == 'x' and r['outer'] and r['k'] != 'dma' \
                        and r['x'] == x and r['y'] == y:
                    inj[(x, y)] = (rid, P)
        else:
            inj[(x, y)] = (('t', x, y), P)
    req = [e for e, k in eps.items() if k != 'vcache']
    allep = list(eps)
    vcs = [e for e, k in eps.items() if k == 'vcache']
    dmas = [e for e, k in eps.items() if k == 'dma']
    res = {}
    for net in ('fwd', 'rev'):
        cdg = defaultdict(set)
        fails, n = [], 0
        if net == 'fwd':
            pairs = [(s, d) for s in req for d in allep if s != d]
            pairs += [(v, d) for v in vcs for d in dmas if v[0] == d[0]]     # vcache misses
        else:
            pairs = [(s, d) for s in allep for d in req if s != d]
            pairs += [(d, v) for v in vcs for d in dmas if v[0] == d[0]]     # fills
        for s, d in pairs:
            rid, pin = inj[s]
            walk(net, routers, links, tunnels, rid, pin, d, cdg, fails, (s, d))
            n += 1
        ok, cyc = acyclic(cdg)
        res[net] = (n, fails, ok, cyc)
    print(f"== {variant}: endpoints={len(eps)} routers={len(routers)}")
    for net, (n, fails, ok, cyc) in res.items():
        kinds = defaultdict(int)
        for f in fails:
            kinds[f[1]] += 1
        print(f"  {net}: {n} pairs, {len(fails)} failures {dict(kinds)}, CDG acyclic={ok}")
        for f in fails[:3]:
            print("     e.g.", f)


if __name__ == '__main__':
    for v in (sys.argv[1:] or ['y_funnel', 'y_noEW', 'y_gap13']):
        main(v)
