"""tools/ci/test_results.py compare: the verdict the auto-fix workflow opens a pull request on."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'tools' / 'ci' / 'test_results.py'
failed = 0


def verdict(before, after):
    with tempfile.TemporaryDirectory() as d:
        b, a = Path(d) / 'b.json', Path(d) / 'a.json'
        for path, data in ((b, before), (a, after)):
            if data is not None:
                path.write_text(json.dumps(data))
        r = subprocess.run([sys.executable, str(SCRIPT), 'compare', str(b), str(a)], capture_output=True, text=True)
        return r.returncode


def run(results, complete=True):
    return {'complete': complete, 'results': {k: {'result': v} for k, v in results.items()}}


def check(got, want, what):
    global failed
    if got != want:
        failed += 1
        print(f'FAIL {what}: exit {got}, wanted {want}')


base = run({'test_a.lua': 'pass', 'test_b.lua': 'fail'})
check(verdict(base, run({'test_a.lua': 'pass', 'test_b.lua': 'fail'})), 0, 'same results are clean')
check(verdict(base, run({'test_a.lua': 'pass', 'test_b.lua': 'pass'})), 0, 'a fixed test is clean')
check(verdict(base, run({'test_a.lua': 'fail', 'test_b.lua': 'fail'})), 1, 'a passing test now failing')
check(verdict(base, run({'test_a.lua': 'timeout', 'test_b.lua': 'fail'})), 1, 'a passing test now hanging')
check(verdict(base, run({'test_b.lua': 'fail'})), 1, 'a passing test deleted')
check(verdict(base, run({'test_a.lua': 'pass', 'test_b.lua': 'fail', 'test_new.lua': 'fail'})), 1,
      'a new test that fails')
check(verdict(base, run({'test_a.lua': 'pass', 'test_b.lua': 'fail', 'test_new.lua': 'pass'})), 0,
      'a new test that passes')
check(verdict(base, run({'test_a.lua': 'pass'}, complete=False)), 2, 'a run killed before the end')
check(verdict(run({'test_a.lua': 'pass'}, complete=False), base), 2, 'the run before the patch killed')
check(verdict(base, None), 2, 'no results file after the patch')
check(verdict(run({}), run({})), 2, 'no tests found is no verdict')

print(f'test_ci_results: {"all passed" if not failed else f"{failed} failed"}')
sys.exit(1 if failed else 0)
