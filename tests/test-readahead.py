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
        for d in ('usr/share/ps5-bazzite-bootc', 'usr/lib64', 'run', 'proc/77', 'proc/78', 'proc/self', 'var/lib/ps5-bazzite-deck'):
            (self.root / d).mkdir(parents=True)
        for d in ('package', 'steamrt64', 'steamapps/common/game', 'logs', 'appcache/librarycache'):
            (self.steam / d).mkdir(parents=True)
        self.system = self.root / 'usr/share/ps5-bazzite-bootc/VERSION'
        self.system.write_text('version=1\ndeck=v1\n')
        self.manifest = self.steam / 'package/steam_client.manifest'
        self.manifest.write_text('1')
        (self.root / 'proc/77/comm').write_text('steamwebhelper\n')
        (self.root / 'proc/78/comm').write_text('gamescope-wl\n')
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

    def test_the_next_image_can_have_the_same_size_and_time(self):
        """Test versions 17 and 18: 259 bytes each, and every file of an image is from 1970."""
        os.utime(self.system, (0, 0))
        self.start()
        self.system.write_text('version=1\ndeck=v2\n')
        os.utime(self.system, (0, 0))
        self.assertIn('is recorded', self.program.replay())

    def test_a_start_with_an_update_of_steam_is_not_recorded(self):
        """Its list was full of what the update had written: 1536 MiB, without the interface and the system's files."""
        self.assertIn('this start is recorded', self.program.replay())
        self.manifest.write_text('a new Steam')
        self.touch(self.files['steamrt64/unused.so'], 0, 400)
        self.assertIn('next one is recorded', self.program.record())
        self.assertFalse(os.path.exists(self.program.LIST))
        self.forget(self.files['steamrt64/unused.so'])
        self.assertRegex(self.start(), 'for the next starts$')
        self.assertNotIn('var/home/ps5/.local/share/Steam/steamrt64/unused.so', self.listed())
        self.assertRegex(self.program.replay(), r'^\d+ files')

    def test_only_game_mode_is_recorded(self):
        """Test version 17's first start ended on the desktop, with Steam's window there."""
        self.start()
        before = self.listed()
        self.system.write_text('version=1\ndeck=v3\n')
        for pid, instead in ((78, 'kwin_wayland'), (78, 'gamescope-sessi'), (77, 'steam')):
            with self.subTest(instead=instead):
                comm = self.root / f'proc/{pid}/comm'
                name = comm.read_text()
                comm.write_text(instead + '\n')
                self.assertIn('this start is recorded', self.program.replay())
                self.assertIn('next start is recorded', self.program.record())
                self.assertEqual(self.listed(), before)
                self.assertIn('nothing changed', self.program.record())
                comm.write_text(name)
        self.assertRegex(self.start(), 'for the next starts$')
        self.assertRegex(self.program.replay(), r'^\d+ files')

    def test_a_link_to_a_home_is_not_a_second_one(self):
        """/var/home/deck -> /var/home/ps5: all of Steam would be on the list twice."""
        (self.root / 'var/home/deck').symlink_to(self.root / 'var/home/ps5')
        self.assertEqual(self.program.homes(), [str(self.root / 'var/home/ps5')])
        self.start()
        self.assertEqual([p for p in self.listed() if '/deck/' in p], [])
        self.assertIn('var/home/ps5/.local/share/Steam/steamrt64/libcef.so', self.listed())

    def test_too_much_leaves_the_largest_out(self):
        self.program.MAX = 100 * PAGE        # libcef.so: 90 pages, appinfo.vdf: 400, libGL.so: 5
        self.assertRegex(self.start(), r'^\d+ files, 0 MiB for the next starts, 1 MiB in large files left out$')
        got = self.listed()
        self.assertNotIn('var/home/ps5/.local/share/Steam/appcache/appinfo.vdf', got)
        self.assertEqual(got['var/home/ps5/.local/share/Steam/steamrt64/libcef.so'], '100+70,380+20')
        self.assertEqual(got['usr/lib64/libGL.so'], '10+5')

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
