# usage: tools/rhi_align.py NULL_VTABLE_ADDR [-o OUT]
# Aligns the FDynamicRHI vtable the exe really has with the one Unreal 5.1.1's headers describe. The game's engine is
# a modified 5.1.1 (extra virtuals), so slot numbers can't be taken from the header alone. The Null RHI is the
# reference: almost all of its methods are one-liners ("{}", "return false", "return nullptr", "return new ..."),
# which compile to recognisable bodies. The header's expected bodies and the exe's actual ones are aligned as two
# sequences; a slot of the exe with no header counterpart is an engine addition ("?").
# Output: "exe_slot header_name expected actual" per line.
import sys, os, re, struct
sys.path.insert(0, os.path.dirname(__file__)); sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "framework", "tools"))
import rhi_slots
from pe import PE
UE = os.path.join(os.path.dirname(__file__), "..", "refs", "UnrealEngine", "Engine", "Source", "Runtime")
DEFS = {"RHI_RAYTRACING": 1}

def bodies(header, cls):
    """name -> [body class per declaration, in declaration order] for the virtuals of a class."""
    text = open(header, encoding="utf-8", errors="replace").read()
    body = rhi_slots.preprocess(rhi_slots.class_body(text, cls), DEFS)
    body = re.sub(r"/\*.*?\*/", "", body, flags=re.S); body = re.sub(r"//[^\n]*", "", body)
    out = {}
    for m in re.finditer(r"\bvirtual\b", body):
        i = m.start(); j = i; par = 0
        while j < len(body) and not (par == 0 and body[j] in ";{"):
            par += body[j] == "("; par -= body[j] == ")"; j += 1
        decl = body[i:j]
        if "(" not in decl: continue
        head = decl[:decl.index("(")]
        name = "~dtor" if "~" in head else re.findall(r"[A-Za-z_]\w*", head)[-1]
        ret = " ".join(head.split()[1:-1])
        if body[j] == ";": k = "F" if "= 0" not in decl[decl.rindex(")"):] else "pure"
        else:
            d = 1; e = j + 1
            while d: d += body[e] == "{"; d -= body[e] == "}"; e += 1
            k = classify_src(body[j + 1:e - 1], ret)
        out.setdefault(name, []).append(k)
    return out

def classify_src(b, ret):
    s = " ".join(b.split())
    s = re.sub(r"\b(check|checkNoEntry|checkf|ensure)\s*\([^;]*\)\s*;", "", s).strip()
    if s == "": return "ret"
    if re.fullmatch(r"return false;", s): return "false"
    if re.fullmatch(r"return true;", s): return "true"
    if re.fullmatch(r"return this;", s): return "this"
    if re.fullmatch(r"return (0|0u|0\.0f|nullptr|NULL|\(\w+\)0);", s): return "nullref" if "Ref" in ret else "zero"
    if re.fullmatch(r"return \w+(RHIRef|Ref)\(\);", s) or re.fullmatch(r"return nullptr;", s) and "Ref" in ret: return "nullref"
    if re.fullmatch(r"return (\d+)u?;", s): return "const"
    return "F"

def classify_exe(pe, a):
    d = pe.read(a, 12)
    if d[0] == 0xc3 or d[:3] == b"\xc2\x00\x00": return "ret"
    if d[:3] == b"\x33\xc0\xc3": return "zero"
    if d[:3] == b"\x32\xc0\xc3": return "false"
    if d[:3] == b"\xb0\x01\xc3": return "true"
    if d[:4] == b"\x48\x8b\xc1\xc3": return "this"
    if d[:11] == b"\x48\xc7\x02\x00\x00\x00\x00\x48\x8b\xc2\xc3": return "nullref"
    if d[0] == 0xb8 and d[5] == 0xc3: return "const"
    return "F"

def main():
    pe = PE("orig.exe"); vt = int(sys.argv[1], 16)
    names = rhi_slots.slots([(UE + "/RHI/Public/DynamicRHI.h", "FDynamicRHI")], DEFS)
    base = bodies(UE + "/RHI/Public/DynamicRHI.h", "FDynamicRHI")
    null = bodies(UE + "/NullDrv/Public/NullRHI.h", "FNullDynamicRHI")
    fallback = bodies(UE + "/RHI/Public/DynamicRHI.h", "FDynamicRHIPSOFallback")
    exp = []
    for n in names:
        nm, _, k = n.partition("#")
        cands = null.get(nm) or fallback.get(nm) or base.get(nm) or ["?"]
        if k or len(base.get(nm, [])) > 1: exp.append("?")          # overloads: which is which is not decided here
        else: exp.append(cands[0] if cands[0] != "pure" else "?")
    exp[0] = "F"
    act = []; addr = []
    while len(act) < len(names) + 40:
        v = struct.unpack("<Q", pe.read(vt + 8 * len(act), 8))[0]
        if not pe.is_code(v): break
        addr.append(v); act.append(classify_exe(pe, v))
    # global alignment; the exe may have extra slots (cheap), the header's slots should all exist (dear)
    def cost(e, a):
        if e == "?" or e == a: return 0
        if {e, a} <= {"zero", "false", "nullref"} : return 2   # a null return, typed differently in the game's build
        return 5
    INS, DEL = 3, 9
    n, m = len(exp), len(act); INF = 10 ** 9
    D = [[INF] * (m + 1) for _ in range(n + 1)]; D[0][0] = 0
    for i in range(n + 1):
        for j in range(m + 1):
            d = D[i][j]
            if d >= INF: continue
            if i < n and j < m and d + cost(exp[i], act[j]) < D[i + 1][j + 1]: D[i + 1][j + 1] = d + cost(exp[i], act[j])
            if j < m and i < n and d + INS < D[i][j + 1]: D[i][j + 1] = d + INS     # an exe slot the header lacks
            if i < n and d + DEL < D[i + 1][j]: D[i + 1][j] = d + DEL
    j = min(range(m + 1), key=lambda x: D[n][x]); i = n; rows = []
    end = j
    while i or j:
        if i and j and D[i][j] == D[i - 1][j - 1] + cost(exp[i - 1], act[j - 1]): rows.append((j - 1, names[i - 1], exp[i - 1], act[j - 1])); i -= 1; j -= 1
        elif j and D[i][j] == D[i][j - 1] + INS: rows.append((j - 1, "?", "-", act[j - 1])); j -= 1
        else: rows.append((-1, names[i - 1], exp[i - 1], "-")); i -= 1
    rows.reverse()
    out = open(sys.argv[sys.argv.index("-o") + 1], "w") if "-o" in sys.argv else sys.stdout
    for s, nm, e, a in rows:
        out.write("%s %s %s %s %s\n" % (s if s >= 0 else "-", nm, e, a, "%x" % addr[s] if s >= 0 else "-"))
    sys.stderr.write("header slots %d, exe slots used %d, cost %d, extra %d, missing %d, mismatched %d\n" % (
        n, end, D[n][end], sum(r[1] == "?" for r in rows), sum(r[0] < 0 for r in rows),
        sum(1 for r in rows if r[0] >= 0 and r[1] != "?" and r[2] not in ("?", r[3]))))

main()
