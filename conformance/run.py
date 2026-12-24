#!/usr/bin/env python3
"""Checks the text format against the official WebAssembly testsuite.

Every valid module of the suite is printed. The output must read back to the
same module with awsm's parser, and with `wasm-tools parse` to one that prints
exactly like the original. awsm must also read what `wasm-tools print` writes,
accept every module the suite gives as text and reject every malformed one
with a typed error. There is no list of known failures: any failure fails the
run.

Usage: run.py CHECKER [--work DIR] [-j N], where CHECKER is built from
conformance/roundtrip.cr. Needs `wasm-tools` on PATH or in WASM_TOOLS.
"""
import argparse, concurrent.futures as cf, glob, json, os, re, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
SPEC_REF = "7296ef2a49f97948933a429d754ef3beb4a132ac"

def sh(*a): subprocess.run(a, check=True)

def fetch(work):
    d = os.path.join(work, "spec")
    if not os.path.isdir(os.path.join(d, ".git")):
        os.makedirs(d, exist_ok=True); sh("git", "init", "-q", d)
        sh("git", "-C", d, "remote", "add", "origin", "https://github.com/WebAssembly/spec.git")
    if subprocess.run(["git", "-C", d, "cat-file", "-e", SPEC_REF], stderr=subprocess.DEVNULL).returncode:
        sh("git", "-C", d, "fetch", "-q", "--depth", "1", "origin", SPEC_REF)
    sh("git", "-C", d, "checkout", "-q", "--force", SPEC_REF)
    return os.path.join(d, "test", "core")

def normalize(text):
    """Rewrites the spellings that mean the same thing to the shortest one, which the encoder emits."""
    # An `else` with nothing in it.
    text = re.sub(rb"(?m)^ *else *\n( *end)", rb"\1", text)
    # A recursion group of one type.
    text = re.sub(rb"(?m)^( *)\(rec\n *(\(type .*\))\n *\)$", rb"\1\2", text)
    # Table 0 of an active element segment.
    name = re.search(rb"\(table (\$\S+) \(;0;\)", text)
    names = b"0" + (b"|" + re.escape(name[1]) if name else b"")
    text = re.sub(rb"(?m)^( *\(elem [^()]*\(;\d+;\) )\(table (?:" + names + rb")\) ", rb"\1", text)
    # Elements of type `(ref func)` given as expressions.
    return re.sub(rb"\(ref func\)((?: \(ref\.func [^()]+\))+)\)$",
                  lambda m: b"func" + re.sub(rb"\(ref\.func ([^()]+)\)", rb"\1", m[1]) + b")", text, flags=re.M)

def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("checker"); a.add_argument("--work", default=os.path.join(HERE, ".work"))
    a.add_argument("-j", type=int, default=os.cpu_count()); o = a.parse_args()
    tools = os.environ.get("WASM_TOOLS") or shutil.which("wasm-tools") or sys.exit("wasm-tools not found")
    core = fetch(o.work); pool = cf.ThreadPoolExecutor(o.j)
    def convert(wast):
        d = os.path.join(o.work, "json", os.path.relpath(wast, core)[:-5].replace(os.sep, "_")); j = os.path.join(d, "t.json")
        if not os.path.exists(j):
            os.makedirs(d, exist_ok=True)
            sh(tools, "json-from-wast", wast, "-o", j + ".tmp", "--wasm-dir", d); os.rename(j + ".tmp", j)
        return j
    out = os.path.join(o.work, "text"); shutil.rmtree(out, ignore_errors=True); os.makedirs(out)
    valid, quoted, malformed = [], [], []
    for j in pool.map(convert, sorted(glob.glob(core + "/**/*.wast", recursive=True))):
        d = os.path.dirname(j)
        for c in json.load(open(j))["commands"]:
            f = c.get("filename", ""); path = os.path.join(d, f)
            if f.endswith(".wat"):
                if c["type"] == "assert_malformed": malformed.append(path)
                elif c["type"] != "assert_invalid": quoted.append(path)
            elif f.endswith(".wasm") and c["type"] not in ("assert_invalid", "assert_malformed"):
                valid.append((path, os.path.join(out, os.path.basename(d) + "_" + f[:-5])))
    def write_text(pair): sh(tools, "print", pair[0], "-o", pair[1] + ".theirs.wat")
    list(pool.map(write_text, valid))
    requests = ([f"print\t{a}\t{b}.wat" for a, b in valid] + [f"same\t{b}.theirs.wat\t{a}" for a, b in valid]
                + [f"accept\t{q}" for q in quoted] + [f"reject\t{m}" for m in malformed])
    r = subprocess.run([o.checker], input="".join(x + "\n" for x in requests), stdout=subprocess.PIPE, text=True, timeout=300)
    *failures, last = r.stdout.splitlines() or [""]
    if r.returncode or last != f"done {len(requests)}": failures += [last, f"checker exited early with {r.returncode}"]
    def compare(pair):
        a, b = pair
        if not os.path.exists(b + ".wat"): return None
        v = subprocess.run([tools, "parse", b + ".wat", "-o", b + ".wasm"], capture_output=True, text=True)
        if v.returncode: return f"{a}\toutput is not accepted: {v.stderr.strip()[:200]}"
        p, q = (subprocess.run([tools, "print", x], capture_output=True).stdout for x in (a, b + ".wasm"))
        if normalize(p) != normalize(q): return f"{a}\toutput means something else"
    failures += filter(None, pool.map(compare, valid))
    for f in failures[:50]: print("FAIL", f.replace(o.work + os.sep, ""))
    print(f"{len(valid)} binary, {len(quoted)} text and {len(malformed)} malformed modules, {len(failures)} failures")
    return 1 if failures or not valid else 0
sys.exit(main())
