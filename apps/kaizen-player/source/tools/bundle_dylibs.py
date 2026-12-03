"""Copies every Homebrew dylib the app needs into Contents/Frameworks and rewrites load paths to @rpath."""
import os, shutil, subprocess, sys

app = sys.argv[1]
exe = os.path.join(app, "Contents/MacOS/KaizenPlayer")
fw = os.path.join(app, "Contents/Frameworks")
os.makedirs(fw, exist_ok=True)

def deps(path):
    out = subprocess.run(["otool", "-L", path], capture_output=True, text=True, check=True).stdout.splitlines()[1:]
    return [l.strip().split(" (")[0] for l in out]

def external(d):
    return d.startswith("/opt/homebrew") or d.startswith("/usr/local/opt") or d.startswith("@rpath") or d.startswith("@loader_path")

def resolve(d, origin):
    if d.startswith("/"):
        return os.path.realpath(d)
    name = os.path.basename(d)
    for base in (os.path.dirname(origin), "/opt/homebrew/lib"):
        cand = os.path.join(base, name)
        if os.path.exists(cand):
            return os.path.realpath(cand)
    raise SystemExit(f"cannot resolve {d} (needed by {origin})")

copied = {}
queue = [(exe, exe)]
while queue:
    target, origin = queue.pop()
    for d in deps(target):
        if not external(d):
            continue
        name = os.path.basename(d)
        if os.path.basename(target) == name:
            continue
        if name not in copied:
            src = resolve(d, origin)
            dst = os.path.join(fw, name)
            shutil.copy2(src, dst)
            os.chmod(dst, 0o755)
            subprocess.run(["install_name_tool", "-id", f"@rpath/{name}", dst], check=True, stderr=subprocess.DEVNULL)
            copied[name] = dst
            queue.append((dst, src))
        subprocess.run(["install_name_tool", "-change", d, f"@rpath/{name}", target], check=True, stderr=subprocess.DEVNULL)

rpaths = subprocess.run(["otool", "-l", exe], capture_output=True, text=True).stdout
if "@executable_path/../Frameworks" not in rpaths:
    subprocess.run(["install_name_tool", "-add_rpath", "@executable_path/../Frameworks", exe], check=True)
for name, dst in copied.items():
    r = subprocess.run(["otool", "-l", dst], capture_output=True, text=True).stdout
    if "@loader_path" not in r:
        subprocess.run(["install_name_tool", "-add_rpath", "@loader_path", dst], check=True, stderr=subprocess.DEVNULL)
# no Homebrew paths may remain
for f in [exe] + list(copied.values()):
    left = [d for d in deps(f) if d.startswith("/opt/homebrew")]
    if left:
        raise SystemExit(f"{f} still links {left}")
print(f"bundled {len(copied)} dylibs")
