# usage: tools/disasm.py ADDR [COUNT]: disassemble orig.exe at ADDR; import slots and UTF-16 / ASCII strings annotated
import sys, os, re, struct, capstone as cs
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "framework", "tools"))
from pe import PE
pe = PE("orig.exe")
md = cs.Cs(cs.CS_ARCH_X86, cs.CS_MODE_64)
def text_at(a):
    try: d = pe.read(a, 96)
    except KeyError: return None
    m = re.match(rb"(?:[\x20-\x7e]\x00){3,}", d)
    if m: return 'L"%s"' % m.group().decode("utf-16le")
    m = re.match(rb"[\x20-\x7e]{4,}", d)
    if m: return '"%s"' % m.group().decode()
    return None
a = int(sys.argv[1], 16); n = int(sys.argv[2]) if len(sys.argv) > 2 else 60
k = 0
for i in md.disasm(pe.read(a, n * 15 + 16), a):
    s = "%x: %s %s" % (i.address, i.mnemonic, i.op_str)
    m = re.search(r"rip ([+-]) (0x[0-9a-f]+)", i.op_str)
    if m:
        t = i.address + i.size + (int(m.group(2), 16) if m.group(1) == "+" else -int(m.group(2), 16))
        s += "   ; %x" % t
        if t in pe.iat: s += " " + pe.iat[t]
        else:
            x = text_at(t)
            if x: s += " " + x
    print(s); k += 1
    if k >= n: break
