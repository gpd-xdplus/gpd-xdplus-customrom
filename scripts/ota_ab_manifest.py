#!/usr/bin/env python3
"""Update lists for the A/B builds' Updater, one static file per published build.

The Updater fetches ota/ab/<incremental>.json, <incremental> being the installed
build's ro.build.version.incremental. Each file offers the newest build: a small
package when one was made from exactly that build, and always the full one.
builds.json is the ledger the files are generated from; never edit either by hand.

  ota_ab_manifest.py add DIR --url-base URL --tag TAG FULL.zip [INCREMENTAL.zip ...]
  ota_ab_manifest.py yank DIR INCREMENTAL     stop offering a build
  ota_ab_manifest.py check DIR                the files match the ledger
  ota_ab_manifest.py list DIR                 published builds, newest first
"""
import argparse
import hashlib
import json
import os
import re
import sys
import zipfile


def die(msg):
	sys.exit(f"ota_ab_manifest: {msg}")


def metadata(path):
	with zipfile.ZipFile(path) as z:
		if "payload.bin" not in z.namelist():
			die(f"{path}: not an A/B package")
		text = z.read("META-INF/com/android/metadata").decode()
	return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


def file_entry(path, meta, url_base):
	sha = hashlib.sha256()
	with open(path, "rb") as f:
		while chunk := f.read(1 << 20):
			sha.update(chunk)
	name = os.path.basename(path)
	return {
		"filename": name,
		"os_patch_level": meta["post-security-patch-level"],
		"os_sdk_level": int(meta["post-sdk-level"]),
		"ota_property_files": meta["ota-property-files"],
		"sha256": sha.hexdigest(),
		"size": os.path.getsize(path),
		"url": f"{url_base.rstrip('/')}/{name}",
	}


def load(d):
	try:
		with open(os.path.join(d, "builds.json")) as f:
			return json.load(f)
	except FileNotFoundError:
		return []


def generate(builds):
	"""{file name: list of updates} for every published build."""
	offered = [b for b in builds if b["offered"]]
	newest = max(offered, key=lambda b: b["datetime"], default=None)
	out = {}
	for b in builds:
		updates = []
		if newest:
			def update(file, label):
				return {
					"datetime": newest["datetime"],
					"files": [file],
					"type": "unofficial",
					"version": newest["version"] + label,
				}
			small = newest["small"].get(b["incremental"])
			if small:
				updates.append(update(small, " (small package)"))
			updates.append(update(newest["full"], " (full package)" if small else ""))
		out[b["incremental"] + ".json"] = updates
	return out


def dump(obj):
	return json.dumps(obj, indent=2) + "\n"


def save(d, builds):
	builds.sort(key=lambda b: b["datetime"], reverse=True)
	os.makedirs(d, exist_ok=True)
	for name, obj in {"builds.json": builds, **generate(builds)}.items():
		with open(os.path.join(d, name), "w") as f:
			f.write(dump(obj))


def add(a):
	builds = load(a.dir)
	known = {b["incremental"]: b for b in builds}
	meta = metadata(a.full)
	if "pre-build-incremental" in meta:
		die(f"{a.full} is an incremental package; the full one comes first")
	version = re.match(r"lineage-([0-9.]+)-", os.path.basename(a.full))
	if not version:
		die(f"{a.full}: no LineageOS version in the name")
	incr, stamp = meta["post-build-incremental"], int(meta["post-timestamp"])
	if not re.fullmatch(r"[A-Za-z0-9._-]+", incr):
		die(f"build incremental {incr!r} cannot be a file name")
	older = [b for b in builds if b["incremental"] != incr]
	if older and stamp <= max(b["datetime"] for b in older):
		die("not newer than every published build: no device would be offered it")
	small = {}
	for path in a.incrementals:
		m = metadata(path)
		pre = m.get("pre-build-incremental")
		if not pre:
			die(f"{path} is not an incremental package")
		if m["post-build-incremental"] != incr:
			die(f"{path} does not lead to {incr}")
		if pre not in known or pre == incr:
			die(f"{path} starts from {pre}, which was never published")
		small[pre] = file_entry(path, m, a.url_base)
	builds = older + [{
		"incremental": incr,
		"datetime": stamp,
		"version": version[1],
		"tag": a.tag,
		"offered": True,
		"full": file_entry(a.full, meta, a.url_base),
		"small": small,
	}]
	save(a.dir, builds)
	print(f"{a.dir}: {a.tag} ({incr}) is offered to {len(builds) - 1} earlier build(s), "
		f"{len(small)} with a small package")


def yank(a):
	builds = load(a.dir)
	hit = [b for b in builds if b["incremental"] == a.incremental]
	if not hit:
		die(f"{a.incremental} is not published")
	hit[0]["offered"] = False
	save(a.dir, builds)
	print(f"{a.dir}: {hit[0]['tag']} ({a.incremental}) is no longer offered")


def check(a):
	builds = load(a.dir)
	want = {"builds.json": builds, **generate(builds)}
	have = set(os.listdir(a.dir))
	bad = sorted(have ^ set(want))
	for name in have & set(want):
		with open(os.path.join(a.dir, name)) as f:
			if f.read() != dump(want[name]):
				bad.append(name)
	if bad:
		die(f"{a.dir} does not match builds.json: {', '.join(bad)}")
	print(f"{a.dir}: {len(builds)} published build(s), lists consistent")


def show(a):
	for b in load(a.dir):
		print(b["incremental"], b["tag"], b["version"], "offered" if b["offered"] else "yanked")


p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = p.add_subparsers(required=True)
c = sub.add_parser("add")
c.add_argument("dir")
c.add_argument("--url-base", required=True)
c.add_argument("--tag", required=True)
c.add_argument("full")
c.add_argument("incrementals", nargs="*")
c.set_defaults(run=add)
c = sub.add_parser("yank")
c.add_argument("dir")
c.add_argument("incremental")
c.set_defaults(run=yank)
for name, run in ("check", check), ("list", show):
	c = sub.add_parser(name)
	c.add_argument("dir")
	c.set_defaults(run=run)
args = p.parse_args()
args.run(args)
