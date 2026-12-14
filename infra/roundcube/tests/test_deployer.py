import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
INSTALLER = (ROOT / 'deployer-acces.sh').read_text(encoding='utf-8')
PLUGIN = ROOT / 'clientele_portail'


class DeploiementTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='portail-test-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.mail = self.root / 'webmail'
        (self.mail / 'config').mkdir(parents=True)
        self.compose = self.mail / 'compose.yaml'
        self.original = 'services:\n  webmail:\n    volumes:\n      - ./config:/var/roundcube/config:ro\n'
        self.compose.write_text(self.original, encoding='utf-8')
        self.logo_config = self.mail / 'config/clientele.php'
        self.logo_config.write_text("<?php\n// Configuration existante et logo\n", encoding='utf-8')
        self.before = self.logo_config.read_bytes()
        fake_home = self.root / 'deploy'
        fake_home.mkdir()
        for name in ('deploy-preprod.sh', 'fix-preprod-routing.sh'):
            path = fake_home / name
            path.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
            path.chmod(0o755)
        bindir = self.root / 'bin'
        bindir.mkdir()
        self.fake(bindir, 'id', '#!/bin/sh\necho 0\n')
        self.fake(bindir, 'sleep', '#!/bin/sh\nexit 0\n')
        self.fake(bindir, 'runuser', '#!/bin/sh\nprintf "runuser\\n" >> "$TEST_CALLS"\n')
        self.fake(bindir, 'docker', '''#!/usr/bin/env python3
import os, sys
a = sys.argv[1:]
with open(os.environ['TEST_CALLS'], 'a', encoding='utf-8') as log:
    log.write('docker ' + ' '.join(a[:4]) + '\\n')
if a[0] == 'inspect':
    print(os.environ['TEST_CONFIG'] if 'Mounts' in a[2] else 'true')
elif a[0] == 'exec':
    assert '<?php' in sys.stdin.read()
elif a[0] == 'compose':
    pass
else:
    raise SystemExit(1)
''')
        self.fake(bindir, 'curl', '''#!/usr/bin/env python3
import os, pathlib, shutil, sys
a = sys.argv[1:]
out = pathlib.Path(a[a.index('-o') + 1])
if any('raw.githubusercontent.com' in x for x in a):
    url = next(x for x in a if 'raw.githubusercontent.com' in x)
    shutil.copyfile(pathlib.Path(os.environ['TEST_PLUGIN']) / url.rsplit('/', 1)[1], out)
elif os.environ.get('TEST_FAIL_HTTP'):
    raise SystemExit(22)
else:
    out.write_text('<a class="clientele-erp-login">ERP</a>', encoding='utf-8')
''')
        self.calls = self.root / 'calls'
        self.env = dict(os.environ, PATH=str(bindir) + ':' + os.environ['PATH'],
                        TEST_CALLS=str(self.calls), TEST_CONFIG=str(self.mail / 'config'),
                        TEST_PLUGIN=str(PLUGIN))
        self.source = INSTALLER.replace('/opt/clientele/webmail', str(self.mail))
        self.source = self.source.replace('/home/clientele-deploy', str(fake_home))
        self.source = self.source.replace('( : < /dev/tty )', 'true').replace('</dev/tty', '</dev/null')

    @staticmethod
    def fake(directory, name, content):
        path = directory / name
        path.write_text(content, encoding='utf-8')
        path.chmod(0o755)

    def run_installer(self):
        return subprocess.run(['bash', '-s', 'a' * 40], input=self.source,
                              text=True, capture_output=True, env=self.env, timeout=20)

    def test_installe_sans_ecraser_logo_et_relance_erp(self):
        result = self.run_installer()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.logo_config.read_bytes(), self.before)
        self.assertIn('./plugins/clientele_portail:', self.compose.read_text())
        self.assertEqual((self.mail / 'plugins/clientele_portail/clientele_portail.php').read_bytes(),
                         (PLUGIN / 'clientele_portail.php').read_bytes())
        self.assertTrue((self.mail / 'config/zz-clientele-portail.php').is_file())
        self.assertEqual(self.calls.read_text().count('runuser'), 2)

    def test_ne_remplace_pas_un_plugin_different(self):
        folder = self.mail / 'plugins/clientele_portail'
        folder.mkdir(parents=True)
        (folder / 'clientele_portail.php').write_text('existant')
        result = self.run_installer()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual((folder / 'clientele_portail.php').read_text(), 'existant')
        self.assertNotIn('runuser', self.calls.read_text())

    def test_restaurer_si_webmail_ne_repond_pas(self):
        self.env['TEST_FAIL_HTTP'] = '1'
        result = self.run_installer()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.compose.read_text(), self.original)
        self.assertEqual(self.logo_config.read_bytes(), self.before)
        self.assertFalse((self.mail / 'config/zz-clientele-portail.php').exists())
        self.assertNotIn('runuser', self.calls.read_text())


if __name__ == '__main__':
    unittest.main()
