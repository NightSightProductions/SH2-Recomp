# usage: tools/rhi_slots.py HEADER CLASS [BASE_HEADER:BASE_CLASS ...] [-D NAME=0|1 ...]
# The vtable layout MSVC gives a class of Unreal's RHI interface, read from the engine's header: one line per slot,
# "index name". Base classes first (single inheritance). MSVC puts virtual functions in declaration order, except that
# the overloads of one name sit together where the first of them was declared, in reverse order of declaration.
import re, sys

def class_body(text, cls):
    m = re.search(r"\b(?:class|struct)\s+(?:\w+_API\s+)?%s\b[^;{]*\{" % re.escape(cls), text)
    if not m: raise SystemExit("class %s not found" % cls)
    i = m.end(); depth = 1; j = i
    while depth:
        c = text[j]
        if c == "{": depth += 1
        elif c == "}": depth -= 1
        j += 1
    return text[i:j - 1]

def preprocess(body, defs):
    out = []; stack = []   # stack of (taken_now, any_taken)
    for line in body.split("\n"):
        s = line.strip()
        m = re.match(r"#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)", s)
        if m:
            k, expr = m.group(1), m.group(2).split("//")[0].strip()
            def ev(e):
                e = re.sub(r"defined\s*\(?\s*(\w+)\s*\)?", lambda x: "1" if x.group(1) in defs else "0", e)
                e = re.sub(r"\b[A-Za-z_]\w*\b", lambda x: str(defs.get(x.group(0), 0)), e)
                e = e.replace("&&", " and ").replace("||", " or ").replace("!", " not ")
                return bool(eval(e))
            if k == "if": v = ev(expr); stack.append([v, v])
            elif k == "ifdef": v = expr in defs; stack.append([v, v])
            elif k == "ifndef": v = expr not in defs; stack.append([v, v])
            elif k == "elif": v = (not stack[-1][1]) and ev(expr); stack[-1][0] = v; stack[-1][1] |= v
            elif k == "else": stack[-1][0] = not stack[-1][1]; stack[-1][1] = True
            else: stack.pop()
            continue
        if all(t for t, _ in stack): out.append(line)
    return "\n".join(out)

def virtuals(body):
    """(name, is_override) of each virtual function declared at the class's own brace depth."""
    body = re.sub(r"/\*.*?\*/", "", body, flags=re.S); body = re.sub(r"//[^\n]*", "", body)
    res = []; depth = 0; i = 0; n = len(body)
    while i < n:
        c = body[i]
        if c == "{": depth += 1
        elif c == "}": depth -= 1
        elif depth == 0 and body.startswith("virtual", i) and not (body[i - 1].isalnum() or body[i - 1] == "_"):
            # the declarator runs to the first ';' or '{' outside parentheses and template brackets
            j = i; par = 0
            while j < n and not (par == 0 and body[j] in ";{"):
                if body[j] == "(": par += 1
                elif body[j] == ")": par -= 1
                j += 1
            decl = body[i:j]
            head = decl[:decl.index("(")] if "(" in decl else decl
            name = "~dtor" if "~" in head else re.findall(r"[A-Za-z_]\w*", head)[-1]
            tail = decl[decl.rindex(")"):] if ")" in decl else ""
            res.append((name, bool(re.search(r"\b(override|final)\b", tail)), signature(decl)))
            i = j; continue
        i += 1
    return res

def signature(decl):
    """The parameter types of a declarator, names and defaults removed: what tells an override from an overload."""
    if "(" not in decl: return ""
    args = decl[decl.index("(") + 1:decl.rindex(")")]
    out = []; depth = 0; cur = ""
    for ch in args + ",":
        if ch in "(<": depth += 1
        elif ch in ")>": depth -= 1
        if ch == "," and depth == 0:
            t = re.sub(r"\s+", " ", cur.split("=")[0]).strip()
            t = re.sub(r"\s*\b[A-Za-z_]\w*$", "", t) if re.search(r"[\s*&]\s*[A-Za-z_]\w*$", t) else t
            if t: out.append(t.replace(" ", ""))
            cur = ""
        else: cur += ch
    return ",".join(out)

def slots(specs, defs):
    table = []   # slot names
    known = set()   # (name, signature) of every slot so far
    for header, cls in specs:
        v = virtuals(preprocess(class_body(open(header, encoding="utf-8", errors="replace").read(), cls), defs))
        order = []; groups = {}
        for name, ov, sig in v:
            if ov or (name, sig) in known: continue   # overrides a base slot
            known.add((name, sig))
            if name == "~dtor" and "~dtor" in table: continue
            if name not in groups: groups[name] = []; order.append(name)
            groups[name].append(name)
        for name in order:
            k = len(groups[name])
            table += [name if k == 1 else "%s#%d" % (name, k - 1 - x) for x in range(k)]   # reverse declaration order
    return table

if __name__ == "__main__":
    a = sys.argv[1:]; defs = {}
    while "-D" in a:
        i = a.index("-D"); k, v = a[i + 1].split("="); defs[k] = int(v); del a[i:i + 2]
    specs = [tuple(x.split(":")) for x in a[2:]] + [(a[0], a[1])]
    for i, n in enumerate(slots(specs, defs)): print(i, n)
