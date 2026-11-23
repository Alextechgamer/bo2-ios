"""Prepare Hijacked's T6 GameWorldMp for a 32-bit guest with independent script string IDs."""
import argparse
import hashlib
import struct
from pathlib import Path


def prepare(zone):
    with zone.open("rb") as stream:
        # The script-string list precedes the asset list. Entry zero is null.
        prefix = stream.read(196608)
        if struct.unpack_from("<II", prefix, 40) != (1606, 0xffffffff):
            raise ValueError("Unexpected script-string table")
        markers = struct.unpack_from("<1606I", prefix, 64)
        if markers[0] or any(v != 0xffffffff for v in markers[1:]):
            raise ValueError("Unexpected script-string reference")
        strings = [b""] + prefix[64 + 4*len(markers):].split(b"\0", 1605)[:1605]
        stream.seek(88437028)
        data = stream.read(205225)
    if hashlib.sha256(data).hexdigest() != "ddbea69ec611e5bbcf5dc931dca6bef786a21b34bc11a50011d3bc7f87487a43":
        raise ValueError("Unexpected GameWorldMp asset")
    image = bytearray()
    pointers = []
    string_ids = []
    cursor = 0

    def allocate(size, alignment, runtime=False):
        nonlocal cursor
        image.extend(bytes(-len(image) % alignment))
        start = len(image)
        if runtime:
            image.extend(bytes(size))
        else:
            if size > len(data)-cursor:
                raise ValueError("Truncated GameWorldMp array")
            image.extend(data[cursor:cursor+size])
            cursor += size
        return start

    def pointer(field, target):
        struct.pack_into("<I", image, field, target)
        pointers.append(field)

    def u32(at):
        return struct.unpack_from("<I", image, at)[0]

    def u16(at):
        return struct.unpack_from("<H", image, at)[0]

    allocate(44, 4)
    name = b"maps/mp/zm_hijacked.d3dbsp\0"
    if data[cursor:cursor+len(name)] != name:
        raise ValueError("Unexpected GameWorldMp name")
    pointer(0, allocate(len(name), 1))
    node_count = u32(4)
    slots = node_count + 128
    nodes = allocate(slots * 144, 4)
    pointer(12, nodes)
    for i in range(slots):
        node = nodes + i*144
        for off in (8, 10, 12, 14, 16):
            index = u16(node+off)
            if index:
                string_ids.append((node+off, strings[index]))
        if u32(node+64):
            count = u16(node+60)
            links = allocate(count*16, 4)
            for j in range(count):
                if u16(links+j*16+4) >= node_count:
                    raise ValueError("Navigation link outside node array")
            pointer(node+64, links)
    pointer(16, allocate(slots*16, 16, runtime=True))
    pointer(24, allocate(u32(20), 1))
    pointer(32, allocate(u32(28), 1))
    roots = u32(36)
    trees = allocate(roots*16, 4)
    pointer(40, trees)

    def tree(at):
        axis = struct.unpack_from("<i", image, at)[0]
        if axis < 0:
            if u32(at+12):
                count = u32(at+8)
                ids = allocate(count*2, 2)
                if any(u16(ids+j*2) >= node_count for j in range(count)):
                    raise ValueError("Navigation tree outside node array")
                pointer(at+12, ids)
        else:
            for field in (at+8, at+12):
                if u32(field):
                    if u32(field) != 0xffffffff:
                        raise ValueError("Unexpected external navigation tree")
                    child = allocate(16, 4)
                    pointer(field, child)
                    tree(child)

    for i in range(roots):
        tree(trees+i*16)
    if cursor != len(data):
        raise ValueError("Unconsumed navigation data")
    # Separate pointer relocations and SL string relocations. A zone index is
    # meaningful only during loading and must never become a live VM string ID.
    fixups = bytearray()
    for field, text in string_ids:
        struct.pack_into("<H", image, field, 0)
        fixups.extend(struct.pack("<IH", field, len(text)) + text)
    header = struct.pack("<4sIII", b"HNV1", len(image), len(pointers), len(string_ids))
    return header + image + struct.pack(f"<{len(pointers)}I", *pointers) + fixups


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zone", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    packed = prepare(args.zone)
    with args.output.open("xb") as out:
        out.write(packed)
