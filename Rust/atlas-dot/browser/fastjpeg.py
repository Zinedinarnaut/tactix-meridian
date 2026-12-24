"""Encode exactly one worker-sized BGRX framebuffer without an RGB staging image.

The optional libturbojpeg.so.0 bindings cover only the compression API.
Dimensions and pixel format are local constants, never request parameters.
"""
import ctypes as c
import sys

from engine import WIDTH, HEIGHT

_BGRX = 3  # TJPF_BGRX
_YUV422, _YUV420 = 1, 2
_LIMIT = 740_000


def _load():
    if not sys.platform.startswith("linux"):
        return None
    try:
        lib = c.CDLL("libturbojpeg.so.0")
        lib.tjInitCompress.argtypes = []
        lib.tjInitCompress.restype = c.c_void_p
        lib.tjCompress2.argtypes = [c.c_void_p, c.c_char_p, c.c_int, c.c_int, c.c_int, c.c_int,
                                   c.POINTER(c.c_void_p), c.POINTER(c.c_ulong), c.c_int, c.c_int, c.c_int]
        lib.tjCompress2.restype = c.c_int
        lib.tjFree.argtypes = [c.c_void_p]
        lib.tjFree.restype = None
        lib.tjDestroy.argtypes = [c.c_void_p]
        lib.tjDestroy.restype = c.c_int
        return lib
    except (OSError, AttributeError):
        return None


_lib = _load()


def settings(preview, compact=False):
    if preview:
        return (46 if compact else 60), _YUV420
    return 78, _YUV422


def encode(raw, preview, compact=False):
    if _lib is None or not isinstance(raw, bytes) or len(raw) != WIDTH * HEIGHT * 4:
        return None
    # Each concurrent capture gets its own encoder and allocation. CDLL
    # releases the interpreter lock while processing the immutable input.
    handle = _lib.tjInitCompress()
    if not handle:
        return None
    jpeg, size = c.c_void_p(), c.c_ulong()
    try:
        quality, sampling = settings(preview, compact)
        for quality, sampling in [(quality, sampling), (min(quality - 8, 54), _YUV420)]:
            result = _lib.tjCompress2(handle, raw, WIDTH, WIDTH * 4, HEIGHT, _BGRX,
                                      c.byref(jpeg), c.byref(size), sampling, quality, 0)
            if result or not jpeg.value:
                return None
            if 0 < size.value <= _LIMIT:
                return c.string_at(jpeg, size.value)
        return None
    finally:
        if jpeg.value:
            _lib.tjFree(jpeg)
        _lib.tjDestroy(handle)
