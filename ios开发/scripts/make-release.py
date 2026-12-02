#!/usr/bin/env python3
"""第 171 条（2026-11-04 用户："新建一个ios发布 我们开发做好了 就把整个源代码复制到ios发布里面 进行付费墙的设置"、
"默认两个都做付费墙 只是一个展示一个不展示"、"ios发布现有的可以都删了"）：从 ios开发 生成 ios发布。

同一份代码，发布版只是打开了开关（`AppEdition.releaseBuild`，见 Wenxia/Services/AgentPurchase.swift），所以要改代码改 ios开发，
再跑一次这个脚本；不在 ios发布 里改。

做的事：
1. 删掉整个 开发/ios发布/，把 ios开发 的代码拷过去（范围和 backup-code.py 一样：不拷 tests/results 证据、tmp、嵌套备份、编译产物）。
2. 打开发布版开关：`static let releaseBuild = false` → true。
3. 工程里的 Bundle ID、桌面名字换成发布版的（默认是开发者账号定下来以前的临时值：local.wenxia.release、"Hesper 发布"，
   和开发版 local.wenxia.app 不同，两个 App 能同时装在手机上；正式上架前用 --bundle-id、--name 换成账号里登记的 ID 和 Hesper）。
4. 工作区改名 Hesper发布.xcworkspace（Xcode 最近打开列表里和开发版分得开）；装机、模拟器两个脚本跟着指到它，装机脚本的 Bundle ID 也换。
   第 173 条（11-04 用户："我要正式的发布版 可以正式编译 开编译优化"）：发布版装机脚本默认用 Release 配置（上架那套：
   没有 #if DEBUG 的代码、整体优化 -O）；开发版照旧 Debug 配置 + 命令行打开优化（回归测试要靠 DEBUG 里的开关）。
5. ios发布/README.md 顶上写一段：哪天从 ios开发 复制的、开关开着、别在这里改代码。
不碰 ios开发，不碰备份、快照。存快照另用 backup-code.py --snapshot。

用法：python3 ios开发/scripts/make-release.py [--bundle-id ID] [--name 名字]
"""
import argparse, datetime, os, re, shutil

ROOT = "<项目根目录>"
DEV = os.path.join(ROOT, "ios开发")
RELEASE = os.path.join(ROOT, "ios发布")
SKIP_DIRS = {".build", ".swiftpm", ".git", "DerivedData", "__pycache__", "backups", "build", "node_modules", "tmp", "xcuserdata"}
SKIP_PATHS = {os.path.join("tests", "results"), os.path.join("ios开发", "tests", "results")}
WORKSPACE = "Hesper发布.xcworkspace"


def replace_once(path, old, new):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    assert text.count(old) == 1, f"{path}：要换的那一处应该正好一个，实际 {text.count(old)} 个：{old}"
    with open(path, "w", encoding="utf-8") as f:
        f.write(text.replace(old, new))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle-id", default="local.wenxia.release")
    parser.add_argument("--name", default="Hesper 发布")
    args = parser.parse_args()

    # 1. 删掉旧的、拷新的。
    if os.path.lexists(RELEASE):
        shutil.rmtree(RELEASE)
    copied = 0
    for dirpath, dirnames, filenames in os.walk(DEV):
        rel_dir = os.path.relpath(dirpath, DEV)
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.endswith(".trace")
                             and os.path.normpath(os.path.join(rel_dir, d)) not in SKIP_PATHS)
        os.makedirs(os.path.join(RELEASE, rel_dir), exist_ok=True)
        for name in sorted(filenames):
            if name == ".DS_Store":
                continue
            source = os.path.join(dirpath, name)
            target = os.path.join(RELEASE, rel_dir, name)
            if os.path.islink(source):
                os.symlink(os.readlink(source), target)
            else:
                shutil.copy2(source, target)
            copied += 1

    # 2. 发布版开关。
    replace_once(os.path.join(RELEASE, "Wenxia/Services/AgentPurchase.swift"),
                 "    static let releaseBuild = false\n", "    static let releaseBuild = true\n")

    # 3. Bundle ID、桌面名字（Debug、Release 两份都换）。
    project = os.path.join(RELEASE, "Wenxia.xcodeproj/project.pbxproj")
    with open(project, encoding="utf-8") as f:
        text = f.read()
    ids = re.findall(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", text)
    names = re.findall(r"INFOPLIST_KEY_CFBundleDisplayName = ([^;]+);", text)
    assert ids == ["local.wenxia.app"] * 2 and names == ["Hesper"] * 2, f"工程里的 ID / 名字和预想的不一样：{ids} {names}"
    quoted = '"' + args.name + '"' if re.search(r"[^A-Za-z0-9_.]", args.name) else args.name
    text = text.replace("PRODUCT_BUNDLE_IDENTIFIER = local.wenxia.app;", f"PRODUCT_BUNDLE_IDENTIFIER = {args.bundle_id};")
    text = text.replace("INFOPLIST_KEY_CFBundleDisplayName = Hesper;", f"INFOPLIST_KEY_CFBundleDisplayName = {quoted};")
    with open(project, "w", encoding="utf-8") as f:
        f.write(text)

    # 4. 工作区、脚本。
    os.rename(os.path.join(RELEASE, "Hesper.xcworkspace"), os.path.join(RELEASE, WORKSPACE))
    install = os.path.join(RELEASE, "scripts/install-ios-device.sh")
    replace_once(install, 'WORKSPACE="<项目根目录>/Hesper.xcworkspace"', f'WORKSPACE="{RELEASE}/{WORKSPACE}"')
    replace_once(install, 'BUNDLE_ID="local.wenxia.app"', f'BUNDLE_ID="{args.bundle_id}"')
    replace_once(install, 'CONFIGURATION="${CONFIGURATION:-Debug}"', 'CONFIGURATION="${CONFIGURATION:-Release}"')
    simulator = os.path.join(RELEASE, "scripts/run-ios-sim.sh")
    with open(simulator, encoding="utf-8") as f:
        sim_text = f.read()
    assert "Hesper.xcworkspace" in sim_text and "local.wenxia.app" in sim_text
    with open(simulator, "w", encoding="utf-8") as f:
        f.write(sim_text.replace("Hesper.xcworkspace", WORKSPACE).replace("local.wenxia.app", args.bundle_id))

    # 5. 说明。
    stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    readme = os.path.join(RELEASE, "README.md")
    with open(readme, encoding="utf-8") as f:
        body = f.read()
    note = (f"> **这是发布版（{stamp} 由 `ios开发/scripts/make-release.py` 从 ios开发 复制生成）**：和 ios开发 是同一份代码，"
            f"只打开了发布版开关（`AppEdition.releaseBuild = true`：Agent 模式要买、不出诊断开关、不存探测历史），"
            f"Bundle ID `{args.bundle_id}`、桌面名字「{args.name}」，工作区 `{WORKSPACE}`，装机脚本默认 Release 配置（正式编译）。**不要在这里改代码**："
            f"改 ios开发，再跑一次那个脚本（会整份删掉重拷）。下面是从 ios开发 拷来的说明，路径照 ios开发 写的。\n\n")
    with open(readme, "w", encoding="utf-8") as f:
        f.write(note + body)
    print(f"{RELEASE}：拷了 {copied} 个文件；发布版开关已打开；Bundle ID {args.bundle_id}；名字 {args.name}；工作区 {WORKSPACE}")


if __name__ == "__main__":
    main()
