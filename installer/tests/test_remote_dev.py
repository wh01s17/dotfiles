"""remote-dev.sh cliente contra un HP simulado: ssh ejecuta en otro HOME."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'tools/remote-dev.sh'

# Drops ssh's options and the host, then runs the command in the fake HP. Its
# /etc/ssh is fake too: on the real HP the hardening file already exists.
FAKE_SSH = r'''#!/usr/bin/env bash
while (($#)); do
  case $1 in
    -O) exit 0 ;;
    -o|-l) shift 2 ;;
    -t) shift ;;
    *) break ;;
  esac
done
shift
printf '%s\n' "$*" >>"$SSH_LOG"
command=$*
cd "$HP_HOME" && HOME=$HP_HOME exec bash -c "${command//\/etc\/ssh/$HP_HOME/etc/ssh}"
'''


@unittest.skipUnless(shutil.which('rsync') and shutil.which('ssh-keygen'),
                     'requiere rsync y ssh-keygen')
class RemoteDevTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.omen, self.hp, self.log = root / 'omen', root / 'hp', root / 'ssh.log'
        stubs = root / 'bin'
        for path in (self.omen / 'workspace', self.hp, stubs):
            path.mkdir(parents=True)
        self.stub(stubs / 'ssh', FAKE_SSH)
        self.stub(stubs / 'zsh', '#!/bin/sh\nexit 0\n')
        self.stub(self.hp / '.local/share/wh01s17/bin/wh01s17-setup-security-sshd',
                  '#!/bin/sh\nmkdir -p "$HOME/etc/ssh/sshd_config.d"\n'
                  ': >"$HOME/etc/ssh/sshd_config.d/10-wh01s17-hardening.conf"\n')
        self.env = {**os.environ, 'HOME': str(self.omen), 'HP_HOME': str(self.hp),
                    'SSH_LOG': str(self.log), 'PATH': f"{stubs}:{os.environ['PATH']}"}
        self.web = self.repo('web', '{"devDependencies": {"@playwright/test": "1"}}')
        self.repo('otro', '{}')

    def stub(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def repo(self, name, package):
        path = self.omen / 'workspace' / name
        (path / 'node_modules').mkdir(parents=True)
        (path / 'node_modules/x.js').write_text('x')
        (path / 'package.json').write_text(package)
        (path / '.gitignore').write_text('node_modules\n.env.local\n')
        (path / '.env.local').write_text('CLAVE=omen\n')
        subprocess.run(['git', 'init', '-q', path], check=True)
        return path

    def client(self, *args):
        return subprocess.run([SCRIPT, 'cliente', *args], env=self.env, text=True,
                              stdin=subprocess.DEVNULL, capture_output=True)

    def test_copies_playwright_repos_and_writes_ssh_config(self):
        (self.omen / '.ssh').mkdir()
        (self.omen / '.ssh/config').write_text('Host otro\n    User x\n')
        for ip in ('192.168.1.5', '192.168.1.6'):
            result = self.client(ip)
            self.assertEqual(result.returncode, 0, result.stderr)
        copied = self.hp / 'workspace/web'
        self.assertEqual((copied / '.env.local').read_text(), 'CLAVE=omen\n')
        self.assertTrue((copied / '.git').is_dir())
        self.assertFalse((copied / 'node_modules').exists())
        self.assertEqual([p.name for p in (self.hp / 'workspace').iterdir()], ['web'])
        self.assertEqual((self.omen / '.ssh/config').read_text(),
                         'Include wh01s17-ryzen.conf\n\nHost otro\n    User x\n')
        self.assertIn('HostName 192.168.1.6',
                      (self.omen / '.ssh/wh01s17-ryzen.conf').read_text())
        # Only the first run: the second one finds passwords already off.
        self.assertEqual(self.log.read_text().count('wh01s17-setup-security-sshd --key='), 1)
        self.assertIn('remote-dev.sh preparar web', self.log.read_text())

    def test_existing_repo_only_receives_missing_env_files(self):
        existing = self.hp / 'workspace/web'
        existing.mkdir(parents=True)
        (existing / 'package.json').write_text('del HP')
        (self.web / 'api').mkdir()
        (self.web / 'api/.env.local').write_text('CLAVE=api\n')
        (existing / '.env.local').write_text('CLAVE=hp\n')
        result = self.client('192.168.1.5', 'web')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((existing / 'package.json').read_text(), 'del HP')
        self.assertEqual((existing / '.env.local').read_text(), 'CLAVE=hp\n')
        self.assertEqual((existing / 'api/.env.local').read_text(), 'CLAVE=api\n')
        self.assertFalse((existing / 'node_modules').exists())

    def test_rejects_bad_arguments_before_connecting(self):
        for args in ((), ('192.168.1.5', 'no-existe'), ('192.168.1.5', '../fuera'),
                     ('-oProxyCommand=x',)):
            self.assertNotEqual(self.client(*args).returncode, 0, args)
        self.assertFalse(self.log.exists())
        self.assertFalse((self.omen / '.ssh').exists())


if __name__ == '__main__':
    unittest.main()
