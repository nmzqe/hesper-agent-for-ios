#!/usr/bin/env python3
"""第 336 条（2026-12-14）：真杀进程的数据库测试。

用户："专门搞一个数据库的测试 尽可能把类似的情况都考虑进去 比如主动关闭 sys强杀 还有就是内存爆满的情况 都试一试"。

用法：python3 scripts/run-db-kill.py <输出目录> [轮数，默认 32] [随机种子，默认 336]
      python3 scripts/run-db-kill.py <输出目录> --disk-full            磁盘满（挂 8 MB 小磁盘，存到满；再来一次半路杀）
      python3 scripts/run-db-kill.py <输出目录> --phone-db <库目录> [轮数]  拿一份真库（conversations.sqlite、-wal、-shm、attachments）：
          开 App 收尾的头 1.5 秒里连杀 6 次，再正常打开查，再在这份库上跑几轮杀进程；跑完卸载回归 App（库里是个人内容）
先要编好回归副本：任意一个批次目录里跑一次 run-verification.py（VERIFY_ONLY 随便一个小块就行），
它把回归 App 编到 ~/Library/Caches/Wenxia-regression/dd。

每一轮：
1. 带 WENXIA_DB_KILL_PHASE=work 打开回归 App，干一个场景（长回答 / 一批工具 / 点中断卡片重试 / 派子代理 / 删对话 / 内存吃紧）。
2. 看到它写了 busy 以后随机等 0～几秒，kill -9（= 手动划掉、系统强杀、内存爆了被杀；大多数轮）或 simctl terminate（少数轮）。
3. 有的轮在"查"的那次打开刚开始就再杀一次（开 App 收尾到一半被杀），再打开。
4. 带 phase=check 正常打开，App 自己查完写 db-kill-check.json（能打开、存进库的一条不少、没有挂着正在生成的、库完整……）。
同一个模拟器容器一轮接一轮用，像真手机一样越攒越多。结束关固定回归模拟器（不删）。
"""
import json, os, random, signal, subprocess, sys, time
from pathlib import Path

CACHE = Path.home() / 'Library/Caches/Wenxia-regression'
APP = CACHE / 'dd/Build/Products/Debug-iphonesimulator/Wenxia.app'
FIXED = 'wenxia-regression-fixed'
BUNDLE = 'local.wenxia.app'
# "点重试"要上一轮在跑工具时被杀留下中断卡片，所以跟在 tools 后面。
CYCLE = ['tools', 'resume', 'stream', 'subagents', 'tools', 'resume', 'delete', 'memory']
# 场景大概多久做完（秒）：杀的时间在 0 到这个数之间随机取，偶尔超过（做完了再杀，闲着被杀也要没事）。
SPAN = {'stream': 8, 'tools': 9, 'resume': 9, 'subagents': 7, 'delete': 5, 'memory': 8}


def sh(args, timeout=180, env=None, check=True):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=timeout, env=env)
    if check and done.returncode != 0:
        raise RuntimeError(f'{args[:4]} 失败：{done.stderr.strip()[:300]}')
    return done.stdout


def fixed_udid():
    devices = json.loads(sh(['xcrun', 'simctl', 'list', 'devices', '--json']))['devices']
    for group in devices.values():
        for device in group:
            if device.get('name') == FIXED and device.get('isAvailable', True):
                return device['udid']
    raise RuntimeError(f'没找到固定回归模拟器 {FIXED}')


def launch(udid, values):
    env = {k: v for k, v in os.environ.items() if not k.startswith('SIMCTL_CHILD_')}
    for key, value in values.items():
        env[f'SIMCTL_CHILD_{key}'] = str(value)
    out = sh(['xcrun', 'simctl', 'launch', udid, BUNDLE], env=env)
    return int(out.strip().rsplit(':', 1)[-1])


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def kill(udid, pid, mode):
    if not alive(pid):
        return 'already-dead'
    if mode == 'terminate':
        sh(['xcrun', 'simctl', 'terminate', udid, BUNDLE], check=False, timeout=30)
    else:
        os.kill(pid, signal.SIGKILL)
    for _ in range(100):
        if not alive(pid):
            return mode
        time.sleep(0.05)
    os.kill(pid, signal.SIGKILL)
    time.sleep(0.3)
    return mode + '+kill9'


def read_json(path):
    try:
        return json.loads(path.read_text())
    except Exception:
        return None


def wait_fresh(path, after, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if path.exists() and path.stat().st_mtime >= after:
            value = read_json(path)
            if value is not None:
                return value
        time.sleep(0.1)
    return None


def disk_full(udid, docs, out):
    """两遍：一遍存到满再查（不杀）；一遍存的半路 kill -9，再打开查。"""
    import shutil, tempfile
    work = Path(tempfile.mkdtemp(prefix='wx-diskfull-'))
    image, mount = work / 'full.dmg', work / 'mnt'
    results = {}
    try:
        sh(['hdiutil', 'create', '-size', '8m', '-fs', 'HFS+', '-volname', 'wxfull', image])
        mount.mkdir()
        sh(['hdiutil', 'attach', '-nobrowse', '-mountpoint', mount, image])
        began = time.time()
        pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'diskfull', 'WENXIA_DB_KILL_DIR': mount})
        results['diskfull'] = wait_fresh(docs / 'db-kill-disk-diskfull.json', began, 120)
        kill(udid, pid, 'kill9')
        rng = random.Random(337)
        for attempt in range(6):
            (docs / 'db-kill-disk-marker.json').unlink(missing_ok=True)
            pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'diskfill', 'WENXIA_DB_KILL_DIR': mount})
            started = time.time() + 30
            while time.time() < started and (read_json(docs / 'db-kill-disk-marker.json') or {}).get('stage') not in ('filling', 'filled'):
                time.sleep(0.02)
            after = round(rng.uniform(0.05, 1.3), 2)
            time.sleep(after)
            mode = kill(udid, pid, 'kill9')
            began = time.time()
            pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'diskcheck', 'WENXIA_DB_KILL_DIR': mount})
            results[f'diskcheck-{attempt + 1}'] = dict(wait_fresh(docs / 'db-kill-disk-diskcheck.json', began, 120) or {'failed': 1, 'checks': []},
                                                     killMode=mode, killAfter=after, filledBeforeKill=(read_json(docs / 'db-kill-disk-marker.json') or {}).get('stage') == 'filled')
            kill(udid, pid, 'kill9')
    finally:
        sh(['hdiutil', 'detach', '-force', mount], check=False)
        shutil.rmtree(work, ignore_errors=True)
    (out / 'db-kill-disk.json').write_text(json.dumps(results, ensure_ascii=False, indent=1) + '\n')
    bad = [k for k, v in results.items() if not v or v.get('failed')]
    print(json.dumps({k: (v or {}).get('passed') for k, v in results.items()} | {'bad': bad}, ensure_ascii=False))
    return 1 if bad else 0


def phone_db(udid, docs, source):
    """把一份真库放进回归 App（App 还没开过），开 App 收尾的头 1.5 秒里连杀 6 次。"""
    import shutil
    folder = docs.parent / 'Library/Application Support/Conversations-v4'
    folder.mkdir(parents=True, exist_ok=True)
    for name in ('conversations.sqlite', 'conversations.sqlite-wal', 'conversations.sqlite-shm'):
        if (source / name).exists():
            shutil.copy2(source / name, folder / name)
    if (source / 'attachments').exists():
        shutil.copytree(source / 'attachments', folder / 'attachments', dirs_exist_ok=True)
    rng = random.Random(338)
    kills = []
    for _ in range(6):
        pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'check', 'WENXIA_DB_KILL_SCENARIO': 'phone-launch', 'WENXIA_DB_KILL_ROUND': 0})
        after = round(rng.uniform(0.02, 1.5), 2)
        time.sleep(after)
        kills.append([after, kill(udid, pid, 'kill9')])
    return kills


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    out = Path(sys.argv[1]).resolve()
    mode = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2].startswith('--') else ''
    phone_source = Path(sys.argv[3]).resolve() if mode == '--phone-db' else None
    if mode == '--phone-db':
        rounds = int(sys.argv[4]) if len(sys.argv) > 4 else 8
        seed = 339
    else:
        rounds = int(sys.argv[2]) if len(sys.argv) > 2 and not mode else 32
        seed = int(sys.argv[3]) if len(sys.argv) > 3 and not mode else 336
    rng = random.Random(seed)
    out.mkdir(parents=True, exist_ok=True)
    if not APP.exists():
        print(f'回归 App 还没编：{APP}')
        return 2
    udid = fixed_udid()
    log = []
    phone_kills = None
    try:
        sh(['xcrun', 'simctl', 'boot', udid], check=False)
        sh(['xcrun', 'simctl', 'bootstatus', udid, '-b'], timeout=900)
        sh(['xcrun', 'simctl', 'uninstall', udid, BUNDLE], check=False)
        sh(['xcrun', 'simctl', 'install', udid, APP])
        docs = Path(sh(['xcrun', 'simctl', 'get_app_container', udid, BUNDLE, 'data']).strip()) / 'Documents'
        docs.mkdir(parents=True, exist_ok=True)
        if mode == '--disk-full':
            return disk_full(udid, docs, out)
        extra = {}
        if phone_source:
            phone_kills = phone_db(udid, docs, phone_source)
            extra = {'WENXIA_DB_KILL_MIN_SESSIONS': 194}
            began = time.time()
            pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'check', 'WENXIA_DB_KILL_SCENARIO': 'phone-open', 'WENXIA_DB_KILL_ROUND': 0} | extra)
            first = wait_fresh(docs / 'db-kill-check.json', began, 180)
            kill(udid, pid, 'kill9')
            log.append({'round': 0, 'scenario': 'phone-open', 'killMode': 'none', 'killAfterBusy': None, 'stageAtKill': '',
                        'launchKillAfter': phone_kills, 'passed': (first or {}).get('passed', 0),
                        'failed': (first or {}).get('failed', 1) if first else 1,
                        'failedChecks': [c['name'] for c in (first or {}).get('checks', []) if not c.get('passed')] if first else ['no check result'],
                        'launchMS': (first or {}).get('launchMS'), 'sessions': (first or {}).get('sessions'),
                        'messages': (first or {}).get('messages'), 'retryCards': (first or {}).get('retryCards')})
            print(json.dumps(log[-1], ensure_ascii=False), flush=True)
        for number in range(1, rounds + 1):
            scenario = CYCLE[(number - 1) % len(CYCLE)]
            began = time.time()
            pid = launch(udid, {'WENXIA_DB_KILL_PHASE': 'work', 'WENXIA_DB_KILL_SCENARIO': scenario, 'WENXIA_DB_KILL_ROUND': number})
            marker = None
            deadline = time.time() + 40
            while time.time() < deadline:
                marker = read_json(docs / 'db-kill-marker.json')
                if marker and marker.get('round') == number and marker.get('stage') in ('busy', 'done', 'not-ready'):
                    break
                time.sleep(0.05)
            # 删对话：一半的轮在点删除后 0.15 秒内就杀（库里还在删的那一下）。
            quick = scenario == 'delete' and rng.random() < 0.5
            delay = round(rng.uniform(0, 0.15) if quick else rng.uniform(0, SPAN[scenario] * 1.15), 3)
            time.sleep(delay)
            at_kill = read_json(docs / 'db-kill-marker.json') or {}
            mode = kill(udid, pid, 'terminate' if rng.random() < 0.15 else 'kill9')
            launch_kill = None
            if rng.random() < 0.25:
                early = launch(udid, {'WENXIA_DB_KILL_PHASE': 'check', 'WENXIA_DB_KILL_SCENARIO': scenario, 'WENXIA_DB_KILL_ROUND': number} | extra)
                launch_kill = round(rng.uniform(0.05, 1.2), 2)
                time.sleep(launch_kill)
                kill(udid, early, 'kill9')
            checked_at = time.time()
            checker = launch(udid, {'WENXIA_DB_KILL_PHASE': 'check', 'WENXIA_DB_KILL_SCENARIO': scenario, 'WENXIA_DB_KILL_ROUND': number} | extra)
            result = wait_fresh(docs / 'db-kill-check.json', checked_at, 90)
            kill(udid, checker, 'kill9')
            failed = [c['name'] for c in (result or {}).get('checks', []) if not c.get('passed')]
            entry = {'round': number, 'scenario': scenario, 'killAfterBusy': delay, 'killMode': mode,
                     'stageAtKill': f"{at_kill.get('stage')} {at_kill.get('detail', '')}".strip(),
                     'launchKillAfter': launch_kill, 'seconds': round(time.time() - began, 1),
                     'passed': (result or {}).get('passed', 0), 'failed': (result or {}).get('failed', 1) if result else 1,
                     'failedChecks': failed if result else ['no check result within 90 s'],
                     'launchMS': (result or {}).get('launchMS'), 'sessions': (result or {}).get('sessions'),
                     'messages': (result or {}).get('messages'), 'retryCards': (result or {}).get('retryCards'),
                     'deletedButBack': (result or {}).get('deletedButBack')}
            log.append(entry)
            print(json.dumps(entry, ensure_ascii=False), flush=True)
            (out / 'db-kill-rounds.json').write_text(json.dumps(log, ensure_ascii=False, indent=1) + '\n')
    finally:
        if phone_source:
            sh(['xcrun', 'simctl', 'uninstall', udid, BUNDLE], check=False)
        sh(['xcrun', 'simctl', 'shutdown', udid], check=False, timeout=120)
    bad = [e for e in log if e['failed']]
    summary = {'rounds': len(log), 'roundsFailed': len(bad), 'seed': seed, 'phoneLaunchKills': phone_kills,
               'byScenario': {s: sum(1 for e in log if e['scenario'] == s) for s in CYCLE},
               'killModes': {m: sum(1 for e in log if e['killMode'].startswith(m)) for m in ('kill9', 'terminate', 'already-dead')},
               'launchKills': sum(1 for e in log if isinstance(e['launchKillAfter'], float))}
    (out / 'db-kill-summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=1) + '\n')
    print(json.dumps(summary, ensure_ascii=False))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
