#!/usr/bin/env python3
"""The offline tests, one file at a time with a time limit each, for the auto-fix workflow.

    python tools/ci/test_results.py run OUT.json          every test file; OUT.json is rewritten after each one
    python tools/ci/test_results.py compare BEFORE.json AFTER.json

`run` records pass, fail or timeout per file. A file still running when the limit is reached is a timeout, never a
pass, and OUT.json only says "complete": true once every file has a result, so a run the job's own timeout killed
is read as incomplete instead of as clean. A file over its limit is stopped with everything it started (its own
process group), so one hanging test cannot hold up the rest.

`compare` prints a Markdown table and exits 0 only when the after-run is complete and every file that passed before
still passes. A file that did not pass before (fail or timeout) cannot prove anything either way, so it is listed as
unverified. A file the patch adds counts as passing before, so a new test that fails blocks the fix. Exit 1: new
failures. Exit 2: a run is incomplete or ran no tests, so nothing can be said.
"""
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# (the workflow runs a copy of this file from outside the checkout, so the checkout is the working directory)
ROOT = Path(os.environ.get('TEST_ROOT') or Path.cwd()).resolve()
TESTS = ROOT / 'tests'
# (they download from BeamNG.Earth and can hang for an hour: CLAUDE.md, "Checking work")
SKIP = {'test_arearoute_e2e.py', 'test_roadgraph_e2e.py'}
LIMIT = int(os.environ.get('TEST_LIMIT', '300'))  # seconds per file


def names():
    files = sorted(TESTS.glob('test_*.lua')) + sorted(TESTS.glob('test_*.py'))
    return [p.name for p in files if p.name not in SKIP]


def save(path, data):
    tmp = Path(str(path) + '.tmp')
    tmp.write_text(json.dumps(data, indent=1))
    tmp.replace(path)


def run(out):
    data = {'complete': False, 'results': {}}
    save(out, data)
    todo = names()
    if not todo:
        print(f'No test files found under {TESTS}', flush=True)
        return 1
    for name in todo:
        start = time.monotonic()
        # (output to a file, not a pipe: a grandchild left holding a pipe would block reading it)
        with tempfile.TemporaryFile() as log:
            p = subprocess.Popen([sys.executable, str(TESTS / 'run_tests.py'), name], cwd=ROOT,
                                 start_new_session=True, stdout=log, stderr=subprocess.STDOUT)
            try:
                p.wait(timeout=LIMIT)
                result = 'pass' if p.returncode == 0 else 'fail'
            except subprocess.TimeoutExpired:
                result = 'timeout'
            try:
                os.killpg(p.pid, signal.SIGKILL)  # (the test and everything it started)
            except ProcessLookupError:
                pass
            p.wait()
            log.seek(0)
            tail = log.read().decode('utf-8', 'replace')[-3000:]
        secs = round(time.monotonic() - start, 1)
        print(f'{name}: {result} ({secs}s)', flush=True)
        if result != 'pass':
            print(tail, flush=True)
        data['results'][name] = {'result': result, 'seconds': secs}
        save(out, data)
    data['complete'] = True
    save(out, data)
    return 0


def load(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return {'complete': False, 'results': {}}


def compare(before_path, after_path):
    before, after = load(before_path), load(after_path)
    b, a = before.get('results', {}), after.get('results', {})
    rows, new, unverified = [], [], []
    for name in sorted(set(b) | set(a)):
        was = b.get(name, {}).get('result', 'not run')
        now = a.get(name, {}).get('result', 'not run')
        if name not in b and now != 'pass':
            new.append(name)
            note = '**new test file, failing**'
        elif was == 'pass' and now != 'pass':
            new.append(name)
            note = '**new failure**'
        elif was != 'pass' and now != 'pass':
            unverified.append(name)
            note = 'already not passing before, unverified'
        elif was != 'pass' and now == 'pass':
            note = 'new test' if name not in b else 'fixed'
        else:
            note = ''
        rows.append(f'| `{name}` | {was} | {now} | {note} |')
    lines = ['| Test file | Before | After | |', '|---|---|---|---|'] + rows
    incomplete = not before.get('complete') or not after.get('complete') or not b or not a
    if incomplete:
        verdict = 'incomplete'
        head = 'A test run did not finish, so there is no verdict on new failures.'
    elif new:
        verdict = 'new-failures'
        head = f'{len(new)} test file(s) that passed before now fail or time out.'
    else:
        verdict = 'clean'
        head = 'No new failures: every test file that passed before still passes.'
        if unverified:
            head += f' {len(unverified)} file(s) were not passing before either, so they say nothing about this fix.'
    print(head + '\n\n' + '\n'.join(lines))
    return {'clean': 0, 'new-failures': 1, 'incomplete': 2}[verdict]


def main(argv):
    if len(argv) == 2 and argv[0] == 'run':
        return run(Path(argv[1]))
    if len(argv) == 3 and argv[0] == 'compare':
        return compare(argv[1], argv[2])
    print(__doc__)
    return 64


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
