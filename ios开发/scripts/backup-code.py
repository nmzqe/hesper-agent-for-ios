#!/usr/bin/env python3
"""Code-only full backup before App source changes (user rule 2026-10-02: back up code, not the whole project).

Copies source, local packages, project/workspace files, scripts and test sources into
<项目根目录>/backups/<stamp>-<purpose>, then re-hashes every copy.
Skips evidence and caches: tests/results, tmp, backups, build products, *.trace.
Root docs are backed up separately, only before doc edits. Never reads the root `url apikey.md`.
Usage: python3 ios开发/scripts/backup-code.py before-<what>
       python3 ios开发/scripts/backup-code.py --snapshot <ios开发|ios发布>
第 171 条（2026-11-04 用户："新建一个文件夹 用来保存不同版本的源代码 并新建ios开发和ios发布两个子文件夹"、"对 就是冻结快照"；
同日改："源码版本 应该多一个级别 就是源码文件夹/版本号文件夹/ ios发布和开发"）：
--snapshot 把一个工程的代码存进 源码版本/<版本号>/<工程>/，版本号按这个工程自己的 MARKETING_VERSION（CURRENT_PROJECT_VERSION），
比如 源码版本/1.0（1）/ios开发/。存完改成只读，以后不动；已经有了就不存（同一版要再存，先把工程里的 build 号加一）。
"""
import datetime, hashlib, json, os, re, shutil, sys

ROOT = "<项目根目录>"
DEV = "ios开发"
SKIP_DIRS = {".build", ".swiftpm", ".git", "DerivedData", "__pycache__", "backups", "build", "node_modules", "tmp", "xcuserdata"}
RELEASE = "ios发布"
# 第 171 条（11-04）：ios发布 里的测试结果、装机记录也不进备份和快照。
SKIP_PATHS = {os.path.join(DEV, "tests", "results"), os.path.join(DEV, "ios开发", "tests", "results"),
              os.path.join(RELEASE, "tests", "results")}
# 第 170 条（2026-11-04）：工作区 问匣.xcworkspace 改名 Hesper.xcworkspace。ios发布 有了以后一起备份。
TREES = [DEV, "Hesper.xcworkspace"] + ([RELEASE] if os.path.isdir(os.path.join(ROOT, RELEASE)) else [])
SNAPSHOTS = os.path.join(ROOT, "源码版本")


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    trees, base = TREES, ROOT
    if sys.argv[1] == "--snapshot":
        tree = sys.argv[2]
        assert tree in (DEV, RELEASE), "只能是 ios开发 或 ios发布"
        # 快照里直接放这个工程的内容（源码版本/1.0（1）/ios开发/Wenxia/…）；根目录那个快捷入口工作区不存（只是指向 ios开发 的一行）。
        trees, base = [tree], os.path.join(ROOT, tree)
        project = open(os.path.join(ROOT, tree, "Wenxia.xcodeproj", "project.pbxproj"), encoding="utf-8").read()
        version = sorted(set(re.findall(r"MARKETING_VERSION = ([^;]+);", project)))
        build = sorted(set(re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", project)))
        assert len(version) == 1 and len(build) == 1, f"工程里版本号不止一个：{version} {build}"
        dest = os.path.join(SNAPSHOTS, f"{version[0]}（{build[0]}）", tree)
        assert not os.path.exists(dest), f"已经有了：{dest}（快照不覆盖；要再存先把 build 号加一）"
    else:
        dest = os.path.join(ROOT, "backups", stamp + "-" + sys.argv[1])
    files, symlinks = [], []
    for tree in trees:
        for dirpath, dirnames, filenames in os.walk(os.path.join(ROOT, tree)):
            rel_dir = os.path.relpath(dirpath, ROOT)
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.endswith(".trace")
                                 and os.path.join(rel_dir, d) not in SKIP_PATHS)
            for name in sorted(filenames):
                if name == ".DS_Store":
                    continue
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, base)
                if os.path.islink(full):
                    symlinks.append(rel)
                    continue
                target = os.path.join(dest, rel)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                shutil.copy2(full, target)
                files.append({"path": rel, "bytes": os.path.getsize(full), "sha256": sha(full)})
    bad = [f["path"] for f in files if sha(os.path.join(dest, f["path"])) != f["sha256"]]
    manifest = {"created": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
                "scope": "代码全量：App 源码、本地包源码、工程与工作区、脚本、测试源码与夹具；不含 tests/results 证据、tmp、嵌套备份、构建产物、录制包；根目录文档另在改文档前单独备份；不读取根测试凭据 url apikey.md",
                "skipped_directory_names": sorted(SKIP_DIRS), "skipped_paths": sorted(SKIP_PATHS),
                "symlinks_skipped": symlinks, "file_count": len(files),
                "total_bytes": sum(f["bytes"] for f in files), "verification_failures": bad, "files": files}
    with open(os.path.join(dest, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)
    with open(os.path.join(dest, "MANIFEST.sha256"), "w", encoding="utf-8") as f:
        for item in files:
            f.write(f"{item['sha256']}  {item['path']}\n")
    if sys.argv[1] == "--snapshot":
        # 快照只读：文件去掉写权限，文件夹也去掉（不能往里加、删）。
        for dirpath, dirnames, filenames in os.walk(dest, topdown=False):
            for name in filenames:
                os.chmod(os.path.join(dirpath, name), 0o444)
            os.chmod(dirpath, 0o555)
    print(json.dumps({"dest": dest, "files": len(files), "bytes": manifest["total_bytes"], "failures": len(bad)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
