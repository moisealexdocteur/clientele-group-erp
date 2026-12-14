import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = (Path(__file__).resolve().parents[1] / 'reprendre-erp-portail.sh').read_text()


class RepriseErpTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='clientele-reprise-test-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.erp = self.root / 'erp-preprod'
        self.erp.mkdir()
        self.compose = self.erp / 'compose.yaml'
        self.original = ('name: clientele-erp-preprod\nservices:\n  web:\n'
                         '    image: ghcr.io/moisealexdocteur/clientele-group-erp-web:sha-old\n'
                         '    networks:\n      - private\nnetworks:\n  private:\n    name: private-net\n')
        self.compose.write_text(self.original)
        (self.erp / '.env').write_text('APP_ENV=preprod\n')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.state = self.root / 'state'
        self.state.write_text('old')
        self.calls = self.root / 'calls'
        self.fake('id', '#!/bin/sh\necho 0\n')
        self.fake('flock', '#!/bin/sh\nexit 0\n')
        self.fake('sleep', '#!/bin/sh\nexit 0\n')
        self.fake('docker', '''#!/usr/bin/env python3
import json, os, pathlib, sys
a = sys.argv[1:]
state = pathlib.Path(os.environ['TEST_STATE'])
calls = pathlib.Path(os.environ['TEST_CALLS'])
with calls.open('a') as f:
    f.write(' '.join(a) + '\\n')
old = 'ghcr.io/moisealexdocteur/clientele-group-erp-web:sha-old'
new = 'ghcr.io/moisealexdocteur/clientele-group-erp-web:sha-a1fa5f9'
if a[0] == 'image':
    if '--format' in a:
        print('sha256:new')
elif a[0] == 'run':
    if os.environ.get('TEST_MISSING_ASSET'):
        sys.exit(1)
    if 'grep -RlF' in a[-1]:
        print('/var/www/public/assets/links.js')
elif a[0] == 'inspect':
    if '--format' in a:
        if '{{.Config.Image}}' in a:
            print(os.environ.get('TEST_APP_IMAGE', 'ghcr.io/moisealexdocteur/clientele-group-erp-app:sha-ca477fb'))
        else:
            print('sha256:new' if state.read_text() == 'new' else 'sha256:old')
    else:
        image = new if state.read_text() == 'new' else old
        print(json.dumps([{'State': {'Running': True}, 'Config': {'Image': image, 'Labels': {}},
                           'NetworkSettings': {'Networks': {'private-net': {}}}}]))
elif a[0] == 'exec':
    print('<html>new</html>')
elif a[0] == 'compose':
    source = pathlib.Path(a[a.index('-f') + 1]).read_text()
    image = next(line.strip().split(' ', 1)[1] for line in source.splitlines() if line.strip().startswith('image: '))
    if 'config' in a:
        print(json.dumps({'name': 'clientele-erp-preprod', 'services': {'web': {'image': image, 'networks': {'private': {}}}},
                          'networks': {'private': {'name': 'private-net'}}}))
    elif 'up' in a:
        state.write_text('new' if image == new else 'old')
else:
    sys.exit(1)
''')
        self.fake('curl', '''#!/usr/bin/env python3
import os, pathlib, sys
a = sys.argv[1:]
out = pathlib.Path(a[a.index('-o') + 1])
url = next(x for x in a if x.startswith('https://'))
state = pathlib.Path(os.environ['TEST_STATE']).read_text()
if '/api/health' in url:
    if os.environ.get('TEST_FAIL_ALL') or (os.environ.get('TEST_FAIL_NEW') and state == 'new'):
        sys.exit(22)
    out.write_text('{"status":"ok","service":"clientele-group-erp-api"}')
elif '/connexion' in url:
    out.write_text('<html>new</html>\\n')
elif '/assets/' in url:
    out.write_text('https://webmail.clientelegroup.tech/')
else:
    sys.exit(22)
''')
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        TEST_STATE=str(self.state), TEST_CALLS=str(self.calls))

    def fake(self, name, content):
        path = self.bin / name
        path.write_text(content)
        path.chmod(0o755)

    def run_script(self):
        return subprocess.run(['bash'], input=SCRIPT.replace('/opt/clientele/erp-preprod', str(self.erp)),
                              text=True, capture_output=True, env=self.env, timeout=20)

    def test_success_changes_only_web(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.state.read_text(), 'new')
        self.assertIn('sha-a1fa5f9', self.compose.read_text())
        self.assertIn('Nouvelle interface ERP et lien webmail confirmés.', result.stdout)
        self.assertFalse(any(line.startswith('pull ') for line in self.calls.read_text().splitlines()))

    def test_unknown_api_version_stops_before_change(self):
        self.env['TEST_APP_IMAGE'] = 'ghcr.io/moisealexdocteur/clientele-group-erp-app:sha-other'
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Compatibilité de l’API à vérifier.', result.stdout)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual(self.state.read_text(), 'old')

    def test_bad_image_fails_without_touching_erp(self):
        self.env['TEST_MISSING_ASSET'] = '1'
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual(self.state.read_text(), 'old')

    def test_existing_api_failure_stops_before_change(self):
        self.env['TEST_FAIL_ALL'] = '1'
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual(self.state.read_text(), 'old')

    def test_api_failure_after_update_rolls_back(self):
        self.env['TEST_FAIL_NEW'] = '1'
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual(self.state.read_text(), 'old')
        self.assertIn('Ancienne interface ERP rétablie.', result.stderr)


if __name__ == '__main__':
    unittest.main()
