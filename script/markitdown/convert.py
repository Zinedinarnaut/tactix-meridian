"""Meridian Office reader. Only accepts a local byte stream from the sandbox launcher."""
import io
import resource
import sys
import zipfile
from pathlib import PurePosixPath

MIB = 1024 * 1024
EXCERPT_BYTES = 32 * 1024
PART = {"docx": "word/document.xml", "pptx": "ppt/presentation.xml", "xlsx": "xl/workbook.xml"}


def validate(stream, kind):
    # All three supported formats are OOXML. Third-party parsers can read
    # members themselves, outside MarkItDown's own archive accounting.
    with zipfile.ZipFile(stream) as package:
        names = set()
        total = 0
        for item in package.infolist():
            name = item.filename
            total += item.file_size
            if (len(names) >= 2048 or total > 48 * MIB or item.file_size > 16 * MIB
                    or item.file_size > max(MIB, 100 * item.compress_size)
                    or item.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                    or item.flag_bits & 1 or name in names or name.startswith("/")
                    or ".." in PurePosixPath(name).parts or "\\" in name
                    or name.lower().endswith("vbaproject.bin")):
                raise ValueError("Unsupported office archive")
            names.add(name)
        if PART[kind] not in names or "[Content_Types].xml" not in names:
            raise ValueError("Unexpected office type")
    stream.seek(0)


def convert(raw, kind):
    if not 0 < len(raw) <= 10 * MIB or kind not in PART:
        raise ValueError("Invalid input")
    stream = io.BytesIO(raw)
    validate(stream, kind)
    # Use only the requested converter. No URI dispatch, autodetection,
    # plugin loading, OCR service, or fallback to a generic ZIP converter.
    from markitdown import ArchiveLimits, StreamInfo
    from markitdown.converters import DocxConverter, PptxConverter, XlsxConverter
    converter = {"docx": DocxConverter, "pptx": PptxConverter, "xlsx": XlsxConverter}[kind]()
    limits = ArchiveLimits(max_member_bytes=16 * MIB, max_total_bytes=48 * MIB,
                           max_entries=2048, max_depth=3)
    result = converter.convert(stream, StreamInfo(extension="." + kind), archive_limits=limits)
    text = result.markdown.strip().encode("utf-8")
    if not text:
        raise ValueError("No content")
    # Frame the bounded UTF-8 preview with a one-byte truncation marker.
    prefix = text[:EXCERPT_BYTES].decode("utf-8", "ignore").encode("utf-8")
    return bytes([len(prefix) < len(text)]) + prefix


if __name__ == "__main__":
    resource.setrlimit(resource.RLIMIT_CPU, (12, 12))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))
    try:
        data = convert(sys.stdin.buffer.read(10 * MIB + 1), sys.argv[1])
    except Exception:
        # Neither document contents nor parser exceptions should enter logs.
        sys.exit(1)
    sys.stdout.buffer.write(data)
