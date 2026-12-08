# usage: tools/vtable.py [--names SLOTFILE] ADDR [ADDR...]: the vtables at these addresses in orig.exe, side by side.
# A vtable ends at the first value that is not a code pointer, or where another relocated symbol starts.
import sys, os, struct
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "framework", "tools"))
from pe import PE
pe = PE("orig.exe")
a = sys.argv[1:]; names = []
if a and a[0] == "--names": names = [l.split()[1] for l in open(a[1])]; a = a[2:]
def table(vt):
    out = []
    while True:
        v = struct.unpack("<Q", pe.read(vt + 8 * len(out), 8))[0]
        if not pe.is_code(v): return out
        out.append(v)
tabs = [table(int(x, 16)) for x in a]
print("slots: " + " ".join("%s=%d" % (x, len(t)) for x, t in zip(a, tabs)) + (" names=%d" % len(names) if names else ""))
for i in range(max(len(t) for t in tabs)):
    print("%3d %-52s %s" % (i, names[i] if i < len(names) else "", " ".join("%9x" % t[i] if i < len(t) else "        -" for t in tabs)))
