"""Confirms that the engine was compiled for modern Apple chips (IlcInstructionSet in build.sh).

Without that setting .NET targets the oldest ARM64 chips, where every Interlocked operation is a
retry loop. With it, each one is a single instruction. Build 55 had 2,400 loops and no single one.
"""
import array
import struct
import sys


def managed_code(data):
    """The compiled C# code: section __managedcode of a 64-bit Mach-O library."""
    offset = 32
    for _ in range(struct.unpack_from('<I', data, 16)[0]):
        command, size = struct.unpack_from('<II', data, offset)
        if command == 0x19:  # LC_SEGMENT_64
            for index in range(struct.unpack_from('<I', data, offset + 64)[0]):
                section = offset + 72 + 80 * index
                if data[section:section + 16].rstrip(b'\0') == b'__managedcode':
                    length, start = struct.unpack_from('<QI', data, section + 40)
                    return data[start:start + length // 4 * 4]
        offset += size
    sys.exit('The engine has no __managedcode section.')


def count(code):
    words = array.array('I')
    words.frombytes(code)
    loops = single = 0
    for word in words:
        if word & 0x3FFFFC00 == 0x085FFC00:  # ldaxr
            loops += 1
        elif word & 0x3FE0FC00 in (0x08E0FC00, 0x38E00000, 0x38E08000):  # casal, ldaddal, swpal
            single += 1
    return loops, single


if __name__ == '__main__':
    with open(sys.argv[1], 'rb') as library:
        loops, single = count(managed_code(library.read()))
    print(f'Engine atomics: {single} single instructions, {loops} retry loops.')
    if single <= loops * 10:
        sys.exit('The engine was not compiled for modern Apple chips; check IlcInstructionSet in build.sh.')
