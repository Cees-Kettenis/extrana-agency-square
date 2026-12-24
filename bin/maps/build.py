"""Build the local, rounded Malaysian location index from a sorted OSM PBF.

Only the offline data maintainer needs protoc and Python's protobuf runtime.
See docs/architecture.md. This tool never reads the agency database.
"""
import gzip
import math
import re
import struct
import sys
import zlib
from array import array
from bisect import bisect_left
from collections import Counter, defaultdict

from fileformat_pb2 import BlobHeader, Blob
from osmformat_pb2 import PrimitiveBlock

STATES = set(range(1, 17))
NAMES = ("name", "name:en", "name:ms", "name:zh", "name:zh-Hans",
         "name:zh-Hant", "alt_name", "loc_name", "old_name", "short_name")
AREAS = {"town", "city", "neighbourhood", "suburb", "locality", "quarter",
         "village", "hamlet", "city_block", "isolated_dwelling"}
WANTED = set(NAMES) | {"highway", "place", "landuse", "building", "tourism",
                       "shop", "addr:postcode", "addr:street"}


def offsets(source):
    # The extract is ordered by nodes, ways and relations. The last blocks
    # identify exactly which boundary ways are needed for the country filter.
    while prefix := source.read(4):
        size, = struct.unpack(">I", prefix)
        header = BlobHeader.FromString(source.read(size))
        if header.type == "OSMData":
            yield source.tell(), header.datasize
        source.seek(header.datasize, 1)


def read_block(source, offset):
    position, size = offset
    source.seek(position)
    blob = Blob.FromString(source.read(size))
    data = zlib.decompress(blob.zlib_data) if blob.zlib_data else blob.raw
    return PrimitiveBlock.FromString(data)


def boundaries(source, blocks):
    by_way = defaultdict(set)
    found = set()
    for offset in reversed(blocks):
        block = read_block(source, offset)
        strings = block.stringtable.s
        for group in block.primitivegroup:
            if group.ways:
                if found != STATES:
                    raise ValueError(f"Missing Malaysian states: {STATES - found}")
                return by_way
            for relation in group.relations:
                tags = {strings[k]: strings[v] for k, v in zip(relation.keys, relation.vals)}
                code = tags.get(b"ISO3166-2", b"")
                if not code.startswith(b"MY-") or tags.get(b"admin_level") != b"4":
                    continue
                region = int(code[3:])
                found.add(region)
                member = 0
                for delta, kind, role in zip(relation.memids, relation.types, relation.roles_sid):
                    member += delta
                    if kind == relation.WAY and strings[role] in (b"inner", b"outer", b""):
                        by_way[member].add(region)
    raise ValueError("No boundary relations in input")


class Regions:
    """Ray crossings of state borders, including holes for federal territories."""

    def __init__(self):
        self.bands = defaultdict(list)
        self.ends = defaultdict(set)

    def add(self, points, states):
        for state in states:
            self.ends[state].symmetric_difference_update([points[0]])
            self.ends[state].symmetric_difference_update([points[-1]])
        for a, b in zip(points, points[1:]):
            (south, west), (north, east) = sorted((a, b))
            if south == north:
                continue
            slope = (east - west) / (north - south)
            mask = sum(1 << s for s in states)
            for band in range(int(south * 100), int(north * 100) + 1):
                self.bands[band].append((south, north, west, slope, mask))

    def region(self, lat, lon):
        mask = 0
        for south, north, west, slope, flag in self.bands[int(lat * 100)]:
            if south <= lat < north and lon < west + (lat - south) * slope:
                mask ^= flag
        # Ignore Singapore, Brunei, neighbouring countries and overlapping claims.
        if mask and mask & (mask - 1) == 0:
            return mask.bit_length() - 1


def labels(tags):
    postcode = tags.get("addr:postcode", "").strip()
    if re.fullmatch("[0-9]{5}", postcode) and postcode != "00000":
        yield "postcode", postcode
    if "addr:street" in tags:
        yield "road", tags["addr:street"]
    if "highway" in tags:
        category = "road"
    elif tags.get("place") in AREAS:
        category = "area"
    elif tags.get("landuse") == "residential":
        category = "estate"
    elif "building" in tags or tags.get("shop") == "mall" or tags.get("tourism") == "hotel":
        category = "building"
    else:
        return
    for key in NAMES:
        if key in tags:
            for name in tags[key].split(";"):
                yield category, name


def collect(source, blocks, borders):
    # Compact parallel arrays avoid storing tens of millions of OSM node objects.
    ids, lats, lons = array("q"), array("i"), array("i")
    locations = defaultdict(set)
    regions = Regions()
    missing = set(borders)

    def point(node_id):
        pos = bisect_left(ids, node_id)
        if pos == len(ids) or ids[pos] != node_id:
            raise ValueError(f"Missing OSM node {node_id}")
        return lats[pos] / 1e7, lons[pos] / 1e7

    def add(tags, lat, lon):
        if not (0.7 < lat < 7.5 and 99.4 < lon < 119.5):
            return
        for kind, name in labels(tags):
            name = " ".join(name.split()).strip('"')
            if not 2 <= len(name) <= 120 or re.search(r"[,<>@]|https?://", name):
                continue
            if kind != "postcode" and (not any(c.isalpha() for c in name)
                                       or (len(name) < 4 and name.isascii())):
                continue
            locations[kind, name].add((lat, lon))

    for offset in blocks:
        block = read_block(source, offset)
        if block.granularity != 100 or block.lat_offset or block.lon_offset:
            raise ValueError("Expected Geofabrik coordinates in 100-nanodegree units")
        strings = [s.decode() for s in block.stringtable.s]
        wanted = {i for i, value in enumerate(strings) if value in WANTED}
        for group in block.primitivegroup:
            if group.nodes:
                raise ValueError("Use a sorted dense-node PBF")
            dense = group.dense
            keys = iter(dense.keys_vals)
            node_id = lat = lon = 0
            for di, dy, dx in zip(dense.id, dense.lat, dense.lon):
                node_id += di
                lat += dy
                lon += dx
                ids.append(node_id)
                lats.append(lat)
                lons.append(lon)
                if key := next(keys, 0):
                    tags = {}
                    while key:
                        value = next(keys)
                        if key in wanted:
                            tags[strings[key]] = strings[value]
                        key = next(keys)
                    if tags:
                        add(tags, lat / 1e7, lon / 1e7)
            for way in group.ways:
                tags = {strings[k]: strings[v] for k, v in zip(way.keys, way.vals) if k in wanted}
                boundary = way.id in borders
                if not boundary and "addr:postcode" not in tags and "addr:street" not in tags and "name" not in tags:
                    continue
                points = []
                node_id = 0
                for delta in way.refs:
                    node_id += delta
                    points.append(point(node_id))
                if boundary:
                    regions.add(points, borders[way.id])
                    missing.discard(way.id)
                if points:
                    ys, xs = zip(*points)
                    add(tags, (min(ys) + max(ys)) / 2, (min(xs) + max(xs)) / 2)
    # A regional extract can omit entire offshore rings. Always reject partial
    # rings, since a single open crossing can misclassify points far inland.
    if missing:
        print(f"Boundary ways outside extract: {sorted(missing)}", file=sys.stderr)
    unpaired = {s: len(p) for s, p in regions.ends.items() if p}
    if unpaired:
        raise ValueError(f"Unpaired state boundary endpoints: {unpaired}")
    return regions, locations


def write_index(regions, locations, path):
    counts = Counter()
    with open(path, "wb") as output, gzip.GzipFile(
        filename="", fileobj=output, mode="wb", mtime=0
    ) as dest:
        dest.write(b"# OpenStreetMap contributors, ODbL 1.0, https://www.openstreetmap.org/copyright\n")
        for (category, name), positions in sorted(locations.items()):
            cells = set()
            for lat, lon in positions:
                state = regions.region(lat, lon)
                if state:
                    cells.add((state, math.floor(lat*100+0.5), math.floor(lon*100+0.5)))
            if cells:
                counts.update({s for s, _, _ in cells})
                values = " ".join(f"{s},{x},{y}" for s,x,y in sorted(cells))
                dest.write(f"{category}\t{name}\t{values}\n".encode())
    if set(counts) != STATES or min(counts.values()) < 100:
        raise ValueError(f"Incomplete coverage: {counts}")
    print(counts)


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as source:
        blocks = list(offsets(source))
        borders = boundaries(source, blocks)
        regions, locations = collect(source, blocks, borders)
    write_index(regions, locations, sys.argv[2])
