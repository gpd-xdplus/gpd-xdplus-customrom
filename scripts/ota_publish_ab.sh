#!/bin/bash
# Publish an A/B update (Android 16 builds): the full package, the small ones
# made from earlier published builds, and the lists the Updater reads (ota/ab/).
# Without --go it only checks and shows what would happen.
#
# Usage: ota_publish_ab.sh BUILD_DIR [--tag TAG] [--go]
#   BUILD_DIR  the OTA build's output: target_files-STAMP-signed.zip,
#              lineage-VERSION-STAMP-UNOFFICIAL-xdplus.zip and any
#              ...-incremental-PREVSTAMP.zip
#   TAG        release tag and published date, default the build's day (YYYYMMDD).
#              A second release on one day needs its own, e.g. 20270115.1
#   --go       upload, then commit and push the lists. Needs branch main.
#   --allow-userdebug  dry runs of development builds only
#
# A small package installs only on an untouched copy of the build it was made
# from; the full one always works, so the lists always carry both.
# Taking an update back: ota_ab_manifest.py yank ota/ab INCREMENTAL, commit, push.
set -euo pipefail
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO="$(dirname "$HERE")"
GH_REPO="${GH_REPO:-gpd-xdplus/gpd-xdplus-customrom}"
BRANCH=main
DIR="" TAG="" GO="" DEBUG_OK=""
while [ $# -gt 0 ]; do
	case "$1" in
		--tag) TAG="$2"; shift 2;;
		--go) GO=1; shift;;
		--allow-userdebug) DEBUG_OK=1; shift;;
		-*) echo "unknown option: $1" >&2; exit 2;;
		*) DIR="$1"; shift;;
	esac
done
[ -d "$DIR" ] || { sed -n '2,19s/^# \{0,1\}//p' "$0"; exit 2; }
die() { echo "ERROR: $*" >&2; exit 4; }

shopt -s nullglob
TFS=("$DIR"/target_files-*-signed.zip)
[ ${#TFS[@]} = 1 ] || die "$DIR must hold exactly one signed target-files, found ${#TFS[@]}"
STAMP="$(basename "${TFS[0]}" | sed -n 's/^target_files-\([0-9]*\)-signed\.zip$/\1/p')"
FULLS=("$DIR"/lineage-*-"$STAMP"-UNOFFICIAL-xdplus.zip)
[ ${#FULLS[@]} = 1 ] || die "no full package for $STAMP in $DIR"
SMALL=("$DIR"/lineage-*-"$STAMP"-UNOFFICIAL-xdplus-incremental-*.zip)
[ -n "$TAG" ] || TAG="${STAMP:0:8}"
[[ "$TAG" =~ ^[0-9]{8}(\.[0-9]+)?$ ]] || die "tag $TAG is not YYYYMMDD or YYYYMMDD.N"

# The package's own metadata names the variant: .../<incremental>:<variant>/<keys>
VARIANT="$(unzip -p "${FULLS[0]}" META-INF/com/android/metadata | sed -n 's/^post-build=.*:\([a-z]*\)\/[^/]*$/\1/p')"
if [ "$VARIANT" != user ]; then
	[ -z "$GO" ] && [ -n "$DEBUG_OK" ] || die "a '${VARIANT:-unknown}' build; only user builds are published"
fi
# The postinstall refuses updates across the /data encryption line; a build
# without that guard could cross it and lose /data.
[ "$(unzip -p "${TFS[0]}" SYSTEM/bin/xdplus_postinstall.sh | sed -n 's/^DATA_ON_DM=//p')" = 1 ] ||
	die "the postinstall lacks the /data encryption guard"
CHANGELOG="docs/changelog/${TAG%%.*}.md"
if [ ! -f "$REPO/$CHANGELOG" ]; then
	[ -z "$GO" ] && echo "note: $CHANGELOG is not written yet" >&2 || die "$CHANGELOG is missing"
fi

# Published names carry the release date, not the build's minute. Hard links,
# so nothing is copied.
PUB="$DIR/publish"
rm -rf "$PUB"; mkdir "$PUB"
VER="$(basename "${FULLS[0]}" | cut -d- -f2)"
FULL="$PUB/lineage-$VER-$TAG-UNOFFICIAL-xdplus.zip"
ln "${FULLS[0]}" "$FULL"
INCS=()
for f in "${SMALL[@]}"; do
	from="$(unzip -p "$f" META-INF/com/android/metadata | sed -n 's/^pre-build-incremental=//p')"
	ptag="$("$HERE/ota_ab_manifest.py" list "$REPO/ota/ab" | awk -v i="$from" '$1 == i {print $2}')"
	[ -n "$ptag" ] || { echo "note: skipping $(basename "$f"): it starts from an unpublished build" >&2; continue; }
	n="$PUB/lineage-$VER-$TAG-UNOFFICIAL-xdplus-incremental-from-$ptag.zip"
	ln "$f" "$n"; INCS+=("$n")
done

URL="https://github.com/$GH_REPO/releases/download/$TAG"
LISTS="$DIR/publish-lists"
rm -rf "$LISTS"; mkdir "$LISTS"
[ -d "$REPO/ota/ab" ] && cp "$REPO"/ota/ab/*.json "$LISTS/"
"$HERE/ota_ab_manifest.py" add "$LISTS" --url-base "$URL" --tag "$TAG" "$FULL" ${INCS[@]+"${INCS[@]}"}
"$HERE/ota_ab_manifest.py" check "$LISTS"
echo "release:  $GH_REPO $TAG ($VARIANT)"
for f in "$PUB"/*.zip; do echo "package:  $(basename "$f") $(stat -c %s "$f") B"; done

if [ -z "$GO" ]; then
	echo "dry run: nothing uploaded or committed; the lists are in $LISTS"
	exit 0
fi

cd "$REPO"
[ "$(git branch --show-current)" = "$BRANCH" ] || die "$REPO must be on $BRANCH"
git fetch -q origin "$BRANCH"
[ -z "$(git rev-list "HEAD..origin/$BRANCH")" ] || die "origin/$BRANCH has commits this checkout lacks"
git diff --quiet HEAD -- "$CHANGELOG" docs/changelog/README.md && git ls-files --error-unmatch "$CHANGELOG" >/dev/null 2>&1 ||
	die "$CHANGELOG and the changelog index must be committed first"
git push -q origin "HEAD:$BRANCH"	# the release page links the changelog

if ! gh release view "$TAG" --repo "$GH_REPO" >/dev/null 2>&1; then
	gh release create "$TAG" --repo "$GH_REPO" --target "$BRANCH" \
		--title "LineageOS $VER for the GPD XD+ — $TAG" \
		--notes "Unofficial LineageOS $VER build for the GPD XD+ (\`xdplus\`).

**What is in this update: [the changelog](https://github.com/$GH_REPO/blob/$BRANCH/$CHANGELOG).**

A device already on release 4 or later gets this in Settings > System > System updates, with its data kept. The small package needs an unmodified system on the exact build it names; the full one always works.

\`\`\`
$(cd "$PUB" && sha256sum ./*.zip | sed 's|\./||')
\`\`\`"
fi
gh release upload "$TAG" "$PUB"/*.zip --repo "$GH_REPO" --clobber
# The lists go last: no device may be sent to a file that is not there.
for f in "$PUB"/*.zip; do
	got="$(curl -sIL --max-time 60 "$URL/$(basename "$f")" | tr -d '\r' | awk 'tolower($1) == "content-length:" {n = $2} END {print n}')"
	[ "$got" = "$(stat -c %s "$f")" ] || die "$(basename "$f") downloads as ${got:-nothing}; the lists were not changed"
done
mkdir -p ota/ab; cp "$LISTS"/*.json ota/ab/
git add ota/ab
git commit -q -m "OTA: publish $(basename "$FULL")" -- ota/ab
git push -q origin "HEAD:$BRANCH"
echo "published $TAG. Devices see it within minutes (raw.githubusercontent.com caches for about 5)."
