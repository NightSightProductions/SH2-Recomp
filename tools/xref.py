# usage: tools/xref.py [-w] STRING|0xADDR...: code in orig.exe that references an address through a RIP-relative
# operand or a rel32 branch, and 8-byte data slots that hold it. STRING: an exact NUL-terminated string (-w: UTF-16).
import sys, os, re, struct, bisect, numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "framework", "tools"))
from pe import PE
pe = PE("orig.exe")
args = sys.argv[1:]; wide = "-w" in args; args = [a for a in args if a != "-w"]
starts = pe.func_starts
def func_of(a):
    i = bisect.bisect_right(starts, a) - 1
    return starts[i] if i >= 0 else 0
def rel_refs(t):
    out = []
    for lo, hi in pe.code_ranges:
        code = np.frombuffer(pe.read(lo, hi - lo), dtype=np.uint8)
        for k in range(4):
            v = np.frombuffer(code[k:k + (len(code) - k) // 4 * 4].tobytes(), dtype="<i4").astype(np.int64)
            pos = lo + k + 4 * np.arange(len(v), dtype=np.int64)
            for p in pos[(pos + 4 + v) == t]: out.append(int(p))
            # (an operand followed by an immediate ends 1, 2 or 4 bytes before the instruction does: also try those)
            for extra in (1, 4):
                for p in pos[(pos + 4 + extra + v) == t]: out.append(int(p))
    return sorted(set(out))
def data_refs(t):
    out = []; pat = struct.pack("<Q", t)
    for name, va, vs, fo, fs, ch in pe.sections:
        if ch & 0x20000000: continue
        d = pe.read(va, vs)
        for m in re.finditer(re.escape(pat), d):
            if m.start() % 8 == 0: out.append(va + m.start())
    return out
for arg in args:
    if arg.startswith("0x"): targets = [int(arg, 16)]
    else:
        targets = []
        pat = (arg.encode("utf-16le") + b"\0\0") if wide else (arg.encode() + b"\0")
        for name, va, vs, fo, fs, ch in pe.sections:
            if ch & 0x20000000: continue
            d = pe.read(va, vs)
            for m in re.finditer(re.escape(pat), d):
                s = m.start()
                if wide and (s % 2 or (s >= 2 and d[s - 2:s] != b"\0\0")): continue
                if not wide and s and d[s - 1] != 0: continue
                targets.append(va + s)
    for t in targets:
        r = rel_refs(t)
        print("%s @%x: code %s | data %s" % (arg, t, " ".join("%x(F_%x)" % (x, func_of(x)) for x in r[:24]),
                                             " ".join("%x" % x for x in data_refs(t)[:12])))
