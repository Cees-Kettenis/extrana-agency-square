"""Make a separate postcode to state/town lookup. GeoNames coordinates are unused."""
from zipfile import ZipFile
import sys

with ZipFile(sys.argv[1]) as archive:
    rows = archive.read("MY.txt").decode().splitlines()
codes = set()
for row in rows:
    country, code, town, state, *_ = row.split("\t")
    if country != "MY" or len(code) != 5 or not code.isdigit():
        raise ValueError(row)
    codes.add((code, state, town))

if len({state for _, state, _ in codes}) != 16:
    raise ValueError("Data must cover all 16 Malaysian states and territories")
print("# GeoNames Malaysia, CC BY 4.0, https://download.geonames.org/export/zip/MY.zip")
for code, state, town in sorted(codes):
    print(code, state, town, sep="\t")
