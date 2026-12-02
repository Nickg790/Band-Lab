"""Read Band Lab raw archive files (raw/raw-YYYY-MM-DD.bin from the phone backup folder) into decoded frames.

  python lab/read_raw_archive.py path/to/raw-2026-12-03.bin      prints a summary

Format (little-endian, repeated): u32 start, u32 end, u32 count, u32 length, zlib blob of (u16 length + frame bytes).
Frames are WHOOP 5.0 format-1 frames; decode them with vendor/whoop5 (decode_frame).
"""
import struct
import sys
import zlib


def frames(path):
    data = open(path, "rb").read()
    i = 0
    while i + 16 <= len(data):
        start, end, count, length = struct.unpack_from("<IIII", data, i)
        i += 16
        blob = data[i:i + length]
        i += length
        plain = zlib.decompress(blob)
        j = 0
        while j + 2 <= len(plain):
            n = plain[j] | plain[j + 1] << 8
            j += 2
            yield plain[j:j + n]
            j += n


if __name__ == "__main__":
    fs = list(frames(sys.argv[1]))
    print(f"{len(fs)} frames")
