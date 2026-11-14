"""Run the production CLI only in copied disposable repositories with stub tools."""
import os, pathlib, shutil, subprocess, tempfile
source = pathlib.Path.cwd()
run = pathlib.Path(tempfile.mkdtemp(prefix='release-preparation-tests-'))
print('Evidence: ' + str(run), flush=True)
def fixture(case):
    root = run / case; root.mkdir()
    shutil.copytree(source / 'scripts', root / 'scripts')
    (root / '01_Project').mkdir(); shutil.copy(source / '01_Project/project.yml', root / '01_Project/project.yml')
    # Fix test identity independently of subsequent version bumps.
    import re
    p = root / '01_Project/project.yml'
    p.write_text(re.sub(r'(MARKETING_VERSION:) .*', r'\1 "1.0"', re.sub(r'(CURRENT_PROJECT_VERSION:) .*', r'\1 "1000"', p.read_text())))
    (root / 'build').mkdir(); (root / 'build/accepted-timestamp-sentinel').write_text('preserve')
    (root / 'releases').mkdir(); (root / 'releases/older.dmg').write_text('older')
    (root / 'appcast.xml').write_text('live feed unchanged')
    (root / 'bin').mkdir()
    for name in ['xcodegen','xcodebuild','find','generate_keys','sign_update','hdiutil','xcrun','codesign','curl']:
        p = root / 'bin' / name; shutil.copy(source / 'scripts/tests/release-fixtures/tool.py', p); p.chmod(0o755)
    env = dict(os.environ, FIXTURE_ROOT=str(root), CASE=case, SPARKLE_BIN=str(root / 'bin'), PATH=str(root / 'bin') + ':' + os.environ['PATH'])
    return root, env
def execute(root, env, arg='1.0'):
    result = subprocess.run(['bash', str(root / 'scripts/release.sh'), arg], env=env, capture_output=True, text=True)
    with (root / 'run.log').open('a') as f: f.write(result.stdout + result.stderr + '\nEXIT=' + str(result.returncode) + '\n')
    assert (root / 'build/accepted-timestamp-sentinel').read_text() == 'preserve', 'accepted build artifact deleted'
    assert (root / 'releases/older.dmg').read_text() == 'older'
    assert (root / 'appcast.xml').read_text() == 'live feed unchanged'
    return result
root, env = fixture('archive-fail')
r = execute(root, env)
assert r.returncode == 37, ('archive producer status', r.returncode)
assert '-exportArchive' not in (root / 'calls').read_text()
assert any('unfiltered archive stderr' in p.read_text() for p in (root / 'build').rglob('archive.log'))
print('PASS archive failure preserves evidence/artifacts and producer exit', flush=True)
# Remaining cases exercise actual release control flow, replacing only external tools.
for case, code in [('export-fail',38),('codesign-fail',39),('notary-fail',40),('staple-fail',41),('sign-fail',42),('notary-rejected',1),('sign-malformed',1),('sign-length',1)] + [(phase+'-'+field,1) for phase in ['archive','export'] for field in ['CFBundleShortVersionString','CFBundleVersion','CFBundleIdentifier','SUPublicEDKey']]:
    root, env = fixture(case); r = execute(root, env)
    assert r.returncode == code, (case, r.returncode, r.stdout, r.stderr)
    assert not (root / 'releases/StillsFromVideo-1.0.dmg').exists(), case
    if case == 'export-fail':
        assert 'hdiutil' not in (root / 'calls').read_text()
        assert any('unfiltered export stderr' in p.read_text() for p in (root / 'build').rglob('export.log'))
    print('PASS ' + case, flush=True)
root, env = fixture('version-mismatch'); r = execute(root, env, '1.0.1'); assert r.returncode != 0
assert not (root / 'calls').exists(), 'version assertion must precede external tools'
root, env = fixture('success'); r = execute(root, env); assert r.returncode == 0, r.stdout+r.stderr
stages = list((root / 'build/release-staging').iterdir()); assert len(stages) == 1
assert (stages[0] / 'appcast-item.xml').exists()
asset = root / 'releases/StillsFromVideo-1.0.dmg'; original = asset.read_bytes()
r = execute(root, env); assert r.returncode != 0; assert asset.read_bytes() == original
assert len(list((root / 'build/release-staging').iterdir())) == 2
asset.unlink(); asset.symlink_to(root / 'missing-target')
r = execute(root, env); assert r.returncode != 0; assert asset.is_symlink()
asset.unlink(); asset.write_bytes(original)
print('PASS silent successful producers, unique staging and no-overwrite promotion including dangling symlink', flush=True)
for case in ['download-missing','download-wrong','download-ok']:
    env['CASE'] = case
    r = subprocess.run(['bash', str(root / 'scripts/verify-release-download.sh'), str(asset), str(stages[0] / 'appcast-item.xml')], env=env, capture_output=True, text=True)
    (root / (case+'.log')).write_text(r.stdout+r.stderr)
    assert (r.returncode == 0) == (case == 'download-ok'), (case, r.stdout, r.stderr)
    assert (root / 'appcast.xml').read_text() == 'live feed unchanged'
    print('PASS ' + case, flush=True)
print('All release preparation tests passed. Evidence: ' + str(run))
