"""Private per-run scratch directories with explicit success cleanup."""
import os
import pathlib
import shutil
import tempfile


class Scratch:
    def __init__(self, parent, prefix):
        self.parent = pathlib.Path(parent)
        self.parent_fd = os.open(self.parent, os.O_RDONLY | os.O_DIRECTORY)
        self.leaf_fd = None
        try:
            self.path = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=self.parent))
            self.name = self.path.name
            self.leaf_fd = os.open(self.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=self.parent_fd)
            self.validate()
        except BaseException:
            self.close()
            raise

    def validate(self):
        try:
            leaf = os.stat(self.name, dir_fd=self.parent_fd, follow_symlinks=False)
            pinned = os.fstat(self.leaf_fd)
            if not (os.path.samefile(self.parent, self.parent_fd)
                    and os.path.samefile(self.path, self.leaf_fd)
                    and (leaf.st_dev, leaf.st_ino) == (pinned.st_dev, pinned.st_ino)):
                raise OSError('scratch identity conflict')
        except OSError as exc:
            raise OSError('scratch identity conflict') from exc
        return self.path

    def finish(self, status):
        try:
            self.validate()
            if status == 0 and os.environ.get('RAVEN_KEEP_TEST_SCRATCH') != '1':
                if not shutil.rmtree.avoids_symlink_attacks:
                    raise OSError('safe directory removal unavailable')
                shutil.rmtree(self.name, dir_fd=self.parent_fd)
            else:
                print(f'Retained scratch: {self.path}')
            return status
        except OSError as exc:
            print('Scratch cleanup failed: identity conflict or removal error', file=__import__('sys').stderr)
            return status or 1
        finally:
            self.close()

    def close(self):
        if self.leaf_fd is not None:
            os.close(self.leaf_fd)
            self.leaf_fd = None
        if self.parent_fd is not None:
            os.close(self.parent_fd)
            self.parent_fd = None
