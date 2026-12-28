"""The list of what a start needs: made once per version, only what was in memory, and read again."""
import importlib.machinery
import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

PROGRAM = Path(__file__).parents[1] / 'image/features/boot/files/usr/libexec/ps5/readahead'
PAGE = 4096


def load(root):
    os.environ['PS5_ROOT'] = str(root)
    loader = importlib.machinery.SourceFileLoader('readahead', str(PROGRAM))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('readahead', loader))
    loader.exec_module(module)
    return module


class Readahead(unittest.TestCase):
    def setUp(self):
        # not in /tmp, which can be memory itself
        self.dir = tempfile.TemporaryDirectory(dir=Path(__file__).parent)
        self.addCleanup(self.dir.cleanup)
        self.addCleanup(os.environ.pop, 'PS5_ROOT', None)
        self.root = Path(self.dir.name)
        self.steam = self.root / 'var/home/ps5/.local/share/Steam'
        for d in ('usr/share/ps5-bazzite-bootc', 'usr/lib64', 'run', 'proc/77', 'proc/self', 'var/lib/ps5-bazzite-deck'):
            (self.root / d).mkdir(parents=True)
        for d in ('package', 'steamrt64', 'steamapps/common/game', 'logs', 'appcache/librarycache'):
            (self.steam / d).mkdir(parents=True)
        (self.root / 'usr/share/ps5-bazzite-bootc/VERSION').write_text('deck=v1\n')
        (self.steam / 'package/steam_client.manifest').write_text('1')
        self.files = {n: self.make(self.steam / n, 400) for n in (
            'steamrt64/libcef.so', 'steamrt64/unused.so', 'steamapps/common/game/data.pak', 'logs/log.txt', 'appcache/appinfo.vdf',
            'appcache/librarycache/1.jpg')}
        self.lib = self.make(self.root / 'usr/lib64/libGL.so', 100)
        (self.root / 'proc/77/maps').write_text(
            '7f00-7f01 r-xp 00000000 00:1f 5 /usr/lib64/libGL.so\n7f02-7f03 r-xp 00000000 00:1f 6 /usr/lib64/gone.so (deleted)\n7f04-7f05 rw-p 0 00:00 0 [heap]\n')
        self.program = load(self.root)
        if self.program.in_memory(self.lib):
            self.skipTest('files stay in memory on this file system')

    def make(self, path, pages):
        path.write_bytes(os.urandom(pages * PAGE - 100))
        with path.open('rb') as f:
            os.fsync(f.fileno())
        self.forget(path)
        return path

    def forget(self, path):
        with path.open('rb') as f:
            os.posix_fadvise(f.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)

    def touch(self, path, first, pages):
        with path.open('rb') as f:
            os.posix_fadvise(f.fileno(), 0, 0, os.POSIX_FADV_RANDOM)
            for p in range(first, first + pages):
                os.pread(f.fileno(), 10, p * PAGE)

    def listed(self):
        lines = (self.root / 'var/lib/ps5-bazzite-deck/readahead.list').read_text().splitlines()
        return {Path(l.split('\t')[0]).relative_to(self.root).as_posix(): l.split('\t')[1] for l in lines[1:]}

    def start(self):
        """One start without a replay: these parts are used, then the recording."""
        self.assertIn('is recorded', self.program.replay())
        self.touch(self.files['steamrt64/libcef.so'], 100, 50)
        self.touch(self.files['steamrt64/libcef.so'], 160, 10)     # close to the first part
        self.touch(self.files['steamrt64/libcef.so'], 380, 20)     # up to the end
        for n in ('appcache/appinfo.vdf', 'steamapps/common/game/data.pak', 'logs/log.txt', 'appcache/librarycache/1.jpg'):
            self.touch(self.files[n], 0, 400)
        self.touch(self.lib, 10, 5)
        return self.program.record()

    def test_records_only_what_was_used(self):
        self.start()
        got = self.listed()
        home = 'var/home/ps5/.local/share/Steam/'
        self.assertEqual(got[home + 'steamrt64/libcef.so'], '100+70,380+20')
        self.assertEqual(got[home + 'appcache/appinfo.vdf'], '0+400')
        self.assertEqual(got['usr/lib64/libGL.so'], '10+5')
        for n in ('steamrt64/unused.so', 'steamapps/common/game/data.pak', 'logs/log.txt', 'appcache/librarycache/1.jpg'):
            self.assertNotIn(home + n, got)

    def test_replay_brings_it_back(self):
        self.start()
        cef = self.files['steamrt64/libcef.so']
        for f in (cef, self.files['appcache/appinfo.vdf'], self.lib):
            self.forget(f)
            self.assertEqual(self.program.in_memory(f), [])
        self.assertRegex(self.program.replay(), r'^\d+ files, \d+ MiB$')
        for _ in range(200):       # the kernel reads on its own
            if self.program.in_memory(cef) and sum(n for _, n in self.program.in_memory(cef)) >= 90:
                break
            os.sched_yield()
            __import__('time').sleep(0.01)
        there = {p for a, n in self.program.in_memory(cef) for p in range(a, a + n)}
        self.assertLessEqual(set(range(100, 170)) | set(range(380, 400)), there)
        self.assertFalse(there & set(range(0, 60)), 'parts that nobody used stay on the drive')
        self.assertFalse(self.root.joinpath('run/ps5-readahead-record').exists())
        self.assertIn('nothing changed', self.program.record())

    def test_a_new_version_is_recorded_again(self):
        self.start()
        for path in ('usr/share/ps5-bazzite-bootc/VERSION', 'var/home/ps5/.local/share/Steam/package/steam_client.manifest'):
            with self.subTest(path=path):
                (self.root / path).write_text('something new')
                self.assertIn('is recorded', self.program.replay())
                self.assertRegex(self.program.record(), 'for the next starts')
                self.assertRegex(self.program.replay(), r'^\d+ files')

    def test_damaged_list_and_missing_files(self):
        self.start()
        self.files['appcache/appinfo.vdf'].unlink()
        path = self.root / 'var/lib/ps5-bazzite-deck/readahead.list'
        path.write_text(path.read_text() + '/no/such/file\t0+5\n' + str(self.lib) + '\tnonsense\n')
        self.assertRegex(self.program.replay(), r'^\d+ files')
        path.write_text('')
        self.assertIn('is recorded', self.program.replay())


if __name__ == '__main__':
    unittest.main()
