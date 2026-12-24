"""A bounded read of a temporary Xvfb display in the service's private tmpfs."""
import os
import stat
import struct

from engine import WIDTH, HEIGHT


class Framebuffer:
    SIZE = WIDTH * HEIGHT * 4

    def __init__(self, directory):
        path = directory / "Xvfb_screen0"
        # Only the dedicated Xvfb instance has started in this new directory.
        # Keep its inode open privately, never expose the pathname to Chromium.
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1:
                raise ValueError("Unexpected framebuffer")
            path.unlink()
            data = os.pread(fd, 100, 0)
            if len(data) != 100:
                raise ValueError("Short XWD header")
            # XWD v7 ZPixmap, 24-bit RGB in little-endian 32-bit words.
            # The variable-length window name and colormap precede the pixels.
            header = struct.unpack(">25I", data)
            size, colors = header[0], header[19]
            offset = size + colors * 12
            if (header[1:8] != (7, 2, 24, WIDTH, HEIGHT, 0, 0) or
                    header[11:13] != (32, WIDTH * 4) or
                    not 100 <= size <= 4096 or colors > 4096 or
                    info.st_size != offset + self.SIZE):
                raise ValueError("Unsupported XWD geometry")
            self.fd, self.offset = fd, offset
        except BaseException:
            os.close(fd)
            raise

    def pixels(self):
        # A snapshot copied from tmpfs, never a live buffer consumed by the
        # JPEG encoder. A disappearing display is handled as a short read.
        data = os.pread(self.fd, self.SIZE, self.offset)
        if len(data) != self.SIZE:
            raise OSError("Incomplete framebuffer")
        return data

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None
