#!/usr/bin/env python3
"""Rewrite a ZIP archive in place with entries in name order and every DOS time and date set to 1980-01-01 00:00."""
import os
import struct
import sys
import tempfile

LOCAL = b'PK\x03\x04'
CENTRAL = b'PK\x01\x02'
END = b'PK\x05\x06'
# DOS time 00:00:00, DOS date 1980-01-01: year 0, month 1, day 1.
TIME_1980 = 0x0000
DATE_1980 = 0x0021
# General purpose bit flag 3: the sizes and the CRC follow the data in a
# descriptor, so the local header does not carry them.
DATA_DESCRIPTOR = 0x08
STORED = 0
DEFLATED = 8
# Zip64 keeps the real sizes in the extra field, which this tool does not read.
ZIP64 = 0xFFFFFFFF


class Entry:
    """One archive member: its central directory record and its stored bytes."""

    def __init__(self, name, record, local, data):
        self.name = name
        self.record = record
        self.local = local
        self.data = data
        self.offset = 0


def label(name):
    """Return a file name for an error message."""
    return name.decode('utf-8', 'replace')


def read_entries(data, path):
    """Return the members of the archive, in the order the central directory lists them.

    The central directory is the authority: each entry names the offset of its
    local header, and both carry a copy of the same time and date. The record
    at the end must account for every byte of the file, and the directory it
    names must end where the record starts.
    """
    end = data.rfind(END)
    if end < 0:
        raise SystemExit(f'{path}: no end of central directory')
    if len(data) < end + 22:
        raise SystemExit(f'{path}: truncated end of central directory')
    count, = struct.unpack_from('<H', data, end + 10)
    size, = struct.unpack_from('<I', data, end + 12)
    start, = struct.unpack_from('<I', data, end + 16)
    comment_length, = struct.unpack_from('<H', data, end + 20)
    if len(data) != end + 22 + comment_length:
        raise SystemExit(f'{path}: trailing bytes after the end of central directory')
    entries = []
    offset = start
    for _ in range(count):
        if len(data) < offset + 46 or data[offset:offset + 4] != CENTRAL:
            raise SystemExit(f'{path}: bad central entry at {offset}')
        name_length, extra_length, entry_comment_length = struct.unpack_from('<HHH', data, offset + 28)
        record_length = 46 + name_length + extra_length + entry_comment_length
        if len(data) < offset + record_length:
            raise SystemExit(f'{path}: truncated central entry at {offset}')
        record = bytes(data[offset:offset + record_length])
        name = record[46:46 + name_length]
        flags, method = struct.unpack_from('<HH', record, 8)
        if flags & DATA_DESCRIPTOR:
            raise SystemExit(f'{path}: entry {label(name)} has a data descriptor, which cannot be rewritten')
        if method not in (STORED, DEFLATED):
            raise SystemExit(
                f'{path}: entry {label(name)} uses compression method {method}, not Stored or Deflate')
        compressed, = struct.unpack_from('<I', record, 20)
        local, = struct.unpack_from('<I', record, 42)
        if compressed == ZIP64 or local == ZIP64:
            raise SystemExit(f'{path}: entry {label(name)} uses zip64, which cannot be rewritten')
        if len(data) < local + 30 or data[local:local + 4] != LOCAL:
            raise SystemExit(f'{path}: bad local header at {local}')
        local_flags, local_method = struct.unpack_from('<HH', data, local + 6)
        if local_flags & DATA_DESCRIPTOR:
            raise SystemExit(f'{path}: entry {label(name)} has a data descriptor, which cannot be rewritten')
        if local_method != method:
            raise SystemExit(f'{path}: entry {label(name)} has a local header of another compression method')
        local_name_length, local_extra_length = struct.unpack_from('<HH', data, local + 26)
        local_compressed, = struct.unpack_from('<I', data, local + 18)
        if local_compressed != compressed:
            raise SystemExit(f'{path}: entry {label(name)} has a local header of another size')
        if bytes(data[local + 30:local + 30 + local_name_length]) != name:
            raise SystemExit(f'{path}: entry {label(name)} has a local header of another name')
        body = local + 30 + local_name_length + local_extra_length
        if body + compressed > len(data):
            raise SystemExit(f'{path}: entry {label(name)} runs past the end of the file')
        header = bytearray(data[local:body])
        struct.pack_into('<HH', header, 10, TIME_1980, DATE_1980)
        entries.append(Entry(name, record, bytes(header), bytes(data[body:body + compressed])))
        offset += record_length
    if offset != start + size:
        raise SystemExit(f'{path}: central directory size does not match its entries')
    if start + size != end:
        raise SystemExit(f'{path}: the central directory does not end at the end of central directory')
    return entries


def build(entries):
    """Return the archive bytes: the entries in name order, then the directory listing them."""
    entries.sort(key=lambda entry: entry.name)
    archive = bytearray()
    for entry in entries:
        entry.offset = len(archive)
        archive += entry.local
        archive += entry.data
    directory = len(archive)
    for entry in entries:
        record = bytearray(entry.record)
        struct.pack_into('<HH', record, 12, TIME_1980, DATE_1980)
        struct.pack_into('<I', record, 42, entry.offset)
        archive += record
    size = len(archive) - directory
    archive += struct.pack('<4sHHHHIIH', END, 0, 0, len(entries), len(entries), size, directory, 0)
    return bytes(archive)


def replace(path, payload):
    """Put the finished archive in place; the old file stays until the new one is whole."""
    target = os.path.realpath(path)
    mode = os.stat(target).st_mode & 0o7777
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(target), prefix='.zip_epoch-')
    try:
        with os.fdopen(handle, 'wb') as stream:
            stream.write(payload)
        os.chmod(temporary, mode)
        os.replace(temporary, target)
    except BaseException:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


def normalize(path):
    """Rewrite one archive in place: the entries in name order, every DOS time and date at the epoch.

    The archive is built whole before the file is touched, so a broken archive
    is left exactly as it was.
    """
    with open(path, 'rb') as stream:
        data = bytearray(stream.read())
    entries = read_entries(data, path)
    payload = build(entries)
    replace(path, payload)
    return len(entries)


if __name__ == '__main__':
    for target in sys.argv[1:]:
        print(target, normalize(target))
